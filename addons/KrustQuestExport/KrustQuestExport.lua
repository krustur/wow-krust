-- Krust Quest Export: shows a window with copyable text listing the character's completed and
-- active quest IDs. Paste the text into a file and feed it to tools/Export-ForeverQuests.ps1
-- with -CompletedFile to see which quests you have left per zone.

local ADDON_NAME = ...
local FORMAT_VERSION = 1
local WINDOW_WIDTH, WINDOW_HEIGHT = 560, 380
local BACKGROUND_COLOR = { 0.03, 0.06, 0.12, 0.95 }
local BORDER_COLOR = { 0.35, 0.55, 0.9, 1 }
local HINT_COLOR = { 0.75, 0.82, 0.95 }

local window, editBox, scrollFrame, statusText

local function setTextureColor(texture, color)
    texture:SetVertexColor(color[1], color[2], color[3], color[4] or 1)
end

local function addPanelChrome(frame, bgColor, borderColor)
    local background = frame:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints(frame)
    background:SetTexture("Interface\\Buttons\\WHITE8X8")
    setTextureColor(background, bgColor)

    local edges = {
        { "TOPLEFT", "TOPRIGHT", "SetHeight" },
        { "BOTTOMLEFT", "BOTTOMRIGHT", "SetHeight" },
        { "TOPLEFT", "BOTTOMLEFT", "SetWidth" },
        { "TOPRIGHT", "BOTTOMRIGHT", "SetWidth" },
    }
    for _, edge in ipairs(edges) do
        local line = frame:CreateTexture(nil, "BORDER")
        line:SetPoint(edge[1], frame, edge[1], 0, 0)
        line:SetPoint(edge[2], frame, edge[2], 0, 0)
        line[edge[3]](line, 1)
        line:SetTexture("Interface\\Buttons\\WHITE8X8")
        setTextureColor(line, borderColor)
    end
end

local function questFlag(value)
    return value == true or value == 1
end

local function sortedUnique(ids)
    local seen, result = {}, {}
    for _, id in ipairs(ids) do
        id = tonumber(id)
        if id and id > 0 and not seen[id] then
            seen[id] = true
            result[#result + 1] = id
        end
    end
    table.sort(result)
    return result
end

local function collectCompletedQuests()
    local ids = {}
    if C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs then
        for _, id in ipairs(C_QuestLog.GetAllCompletedQuestIDs() or {}) do
            ids[#ids + 1] = id
        end
    elseif GetQuestsCompleted then
        for id in pairs(GetQuestsCompleted() or {}) do
            ids[#ids + 1] = id
        end
    end
    return sortedUnique(ids)
end

local function collectActiveQuests()
    local ids = {}
    local modern = C_QuestLog and C_QuestLog.GetNumQuestLogEntries and C_QuestLog.GetInfo
    local getCount = modern and C_QuestLog.GetNumQuestLogEntries or GetNumQuestLogEntries
    if not getCount or (not modern and not GetQuestLogTitle) then
        return ids
    end

    local function getInfo(index)
        if modern then
            return C_QuestLog.GetInfo(index)
        end
        local title, _, _, isHeader, isCollapsed, _, _, questID = GetQuestLogTitle(index)
        return { title = title, isHeader = isHeader, isCollapsed = isCollapsed, questID = questID }
    end

    local expand, collapse
    if modern and C_QuestLog.ExpandQuestHeader and C_QuestLog.CollapseQuestHeader then
        expand, collapse = C_QuestLog.ExpandQuestHeader, C_QuestLog.CollapseQuestHeader
    elseif not modern then
        expand, collapse = ExpandQuestHeader, CollapseQuestHeader
    end

    local expandedHeaders = {}
    local i = 1
    while i <= (getCount() or 0) do
        local info = getInfo(i)
        if info and questFlag(info.isHeader) then
            if questFlag(info.isCollapsed) and expand and collapse then
                expand(i)
                expandedHeaders[#expandedHeaders + 1] = i
            end
        elseif info and info.questID then
            ids[#ids + 1] = info.questID
        end
        i = i + 1
    end
    for j = #expandedHeaders, 1, -1 do
        collapse(expandedHeaders[j])
    end
    return sortedUnique(ids)
end

local function joinIds(ids)
    local parts = {}
    for index, id in ipairs(ids) do
        parts[index] = tostring(id)
    end
    return table.concat(parts, ",")
end

local function safeCall(fn, ...)
    if type(fn) ~= "function" then
        return nil
    end
    local ok, first, second = pcall(fn, ...)
    if ok then
        return first, second
    end
    return nil
end

local function buildExportText()
    local completed = collectCompletedQuests()
    local active = collectActiveQuests()
    local name, realm = safeCall(UnitName, "player"), safeCall(GetRealmName)
    local character = name or "Unknown"
    if realm and realm ~= "" then
        character = character .. "-" .. realm
    end
    local faction = safeCall(UnitFactionGroup, "player") or ""
    local race = safeCall(UnitRace, "player") or ""
    local class = safeCall(UnitClass, "player") or ""
    local level = safeCall(UnitLevel, "player") or 0
    local when = date and date("%Y-%m-%d %H:%M") or ""

    local lines = {
        "# KrustQuestExport v" .. FORMAT_VERSION,
        "# Copy everything in this box (Ctrl+A, Ctrl+C) and save it as a .txt file.",
        "# Use it with: Export-ForeverQuests.ps1 -CompletedFile <file>",
        "character=" .. character,
        "level=" .. tostring(level),
        "faction=" .. faction,
        "race=" .. race,
        "class=" .. class,
        "date=" .. when,
        "completedCount=" .. #completed,
        "activeCount=" .. #active,
        "completed=" .. joinIds(completed),
        "active=" .. joinIds(active),
    }
    return table.concat(lines, "\n"), #completed, #active
end

local function refreshExport()
    if not editBox then
        return
    end
    local text, completedCount, activeCount = buildExportText()
    editBox:SetText(text)
    if editBox.SetCursorPosition then
        editBox:SetCursorPosition(0)
    end
    if scrollFrame and scrollFrame.SetVerticalScroll then
        scrollFrame:SetVerticalScroll(0)
    end
    if statusText then
        statusText:SetText(string.format("%d completed, %d active quests", completedCount, activeCount))
    end
end

local function selectAll()
    if not editBox then
        return
    end
    editBox:SetFocus()
    editBox:HighlightText()
end

local function createWindow()
    window = CreateFrame("Frame", "KrustQuestExportWindow", UIParent)
    table.insert(UISpecialFrames, "KrustQuestExportWindow")
    window:SetWidth(WINDOW_WIDTH)
    window:SetHeight(WINDOW_HEIGHT)
    window:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    window:SetMovable(true)
    window:EnableMouse(true)
    window:RegisterForDrag("LeftButton")
    window:SetClampedToScreen(true)
    window:SetScript("OnDragStart", function(self) self:StartMoving() end)
    window:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    if window.SetFrameStrata then
        window:SetFrameStrata("DIALOG")
    end
    addPanelChrome(window, BACKGROUND_COLOR, BORDER_COLOR)

    local title = window:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOPLEFT", window, "TOPLEFT", 10, -8)
    title:SetText("Krust Quest Export")

    local hint = window:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    hint:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
    hint:SetText("Click Select All, then press Ctrl+C and paste the text into a file outside the game.")
    hint:SetTextColor(HINT_COLOR[1], HINT_COLOR[2], HINT_COLOR[3])

    local closeButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    closeButton:SetWidth(64)
    closeButton:SetHeight(18)
    closeButton:SetPoint("TOPRIGHT", window, "TOPRIGHT", -8, -6)
    closeButton:SetText("Close")
    closeButton:SetScript("OnClick", function() window:Hide() end)

    local refreshButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    refreshButton:SetWidth(72)
    refreshButton:SetHeight(18)
    refreshButton:SetPoint("RIGHT", closeButton, "LEFT", -4, 0)
    refreshButton:SetText("Refresh")
    refreshButton:SetScript("OnClick", refreshExport)

    local selectButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    selectButton:SetWidth(84)
    selectButton:SetHeight(18)
    selectButton:SetPoint("RIGHT", refreshButton, "LEFT", -4, 0)
    selectButton:SetText("Select All")
    selectButton:SetScript("OnClick", selectAll)

    local textBackground = CreateFrame("Frame", nil, window)
    textBackground:SetPoint("TOPLEFT", window, "TOPLEFT", 10, -44)
    textBackground:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -10, 26)
    addPanelChrome(textBackground, { 0, 0, 0, 0.6 }, { 0.25, 0.35, 0.55, 1 })

    scrollFrame = CreateFrame("ScrollFrame", "KrustQuestExportScrollFrame", textBackground, "UIPanelScrollFrameTemplate")
    scrollFrame:SetPoint("TOPLEFT", textBackground, "TOPLEFT", 6, -6)
    scrollFrame:SetPoint("BOTTOMRIGHT", textBackground, "BOTTOMRIGHT", -28, 6)

    editBox = CreateFrame("EditBox", "KrustQuestExportEditBox", scrollFrame)
    editBox:SetMultiLine(true)
    editBox:SetAutoFocus(false)
    editBox:SetFontObject(ChatFontNormal)
    editBox:SetMaxLetters(0)
    editBox:SetWidth(WINDOW_WIDTH - 60)
    editBox:SetHeight(WINDOW_HEIGHT - 90)
    editBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    if ScrollingEdit_OnCursorChanged then
        editBox:SetScript("OnCursorChanged", function(self, x, y, w, h)
            ScrollingEdit_OnCursorChanged(self, x, y, w, h)
        end)
    end
    scrollFrame:SetScrollChild(editBox)

    statusText = window:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    statusText:SetPoint("BOTTOMLEFT", window, "BOTTOMLEFT", 10, 8)
    statusText:SetText("")
    statusText:SetTextColor(HINT_COLOR[1], HINT_COLOR[2], HINT_COLOR[3])

    window:SetScript("OnShow", refreshExport)
    window:Hide()
end

local function showWindow()
    if not window then
        createWindow()
    end
    window:Show()
    refreshExport()
end

local function toggleWindow()
    if window and window:IsShown() then
        window:Hide()
    else
        showWindow()
    end
end

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:SetScript("OnEvent", function(_, eventName)
    if eventName == "PLAYER_LOGIN" then
        -- Older clients only send completed quest data after an explicit request.
        if QueryQuestsCompleted then
            QueryQuestsCompleted()
        end
        print("Krust Quest Export loaded. Type /kqe to open the export window.")
    end
end)

SLASH_KRUSTQUESTEXPORT1 = "/kqe"
SLASH_KRUSTQUESTEXPORT2 = "/krustexport"
SlashCmdList.KRUSTQUESTEXPORT = function(message)
    local command = (message or ""):match("^%s*(.-)%s*$"):lower()
    if command == "show" then
        showWindow()
    elseif command == "hide" then
        if window then window:Hide() end
    elseif command == "" or command == "toggle" then
        toggleWindow()
    else
        print("Krust Quest Export: usage /kqe [show | hide | toggle]")
    end
end

-- Exposed for tests and other addons.
KrustQuestExport = {
    addonName = ADDON_NAME,
    buildExportText = buildExportText,
    collectCompletedQuests = collectCompletedQuests,
    collectActiveQuests = collectActiveQuests,
    toggleWindow = toggleWindow,
    showWindow = showWindow,
}
