-- Run from the repository root: lua5.1 addons/KrustQuestExport/tests.lua
local frames, objects, output
local questEntries, completedIds

local function newObject()
    local object = { shown = true, scripts = {} }
    objects[#objects + 1] = object
    function object:SetWidth(value) self.width = value end
    function object:SetHeight(value) self.height = value end
    function object:GetWidth() return self.width end
    function object:GetHeight() return self.height end
    function object:SetPoint(...) self.point = { ... } end
    function object:SetAllPoints(...) self.allPoints = { ... } end
    function object:SetTexture(...) self.texture = { ... } end
    function object:SetVertexColor(...) self.color = { ... } end
    function object:SetText(value) self.text = value end
    function object:GetText() return self.text end
    function object:SetTextColor(...) self.textColor = { ... } end
    function object:Show() self.shown = true; if self.scripts.OnShow then self.scripts.OnShow(self) end end
    function object:Hide() self.shown = false end
    function object:IsShown() return self.shown end
    function object:SetMovable(value) self.movable = value end
    function object:EnableMouse(value) self.mouse = value end
    function object:RegisterForDrag(value) self.dragButton = value end
    function object:SetClampedToScreen(value) self.clamped = value end
    function object:SetFrameStrata(value) self.strata = value end
    function object:StartMoving() self.moving = true end
    function object:StopMovingOrSizing() self.moving = false end
    function object:SetScrollChild(child) self.scrollChild = child end
    function object:SetVerticalScroll(value) self.verticalScroll = value end
    function object:SetMultiLine(value) self.multiLine = value end
    function object:SetAutoFocus(value) self.autoFocus = value end
    function object:SetFontObject(value) self.fontObject = value end
    function object:SetMaxLetters(value) self.maxLetters = value end
    function object:SetCursorPosition(value) self.cursor = value end
    function object:SetFocus() self.focused = true end
    function object:ClearFocus() self.focused = false end
    function object:HighlightText() self.highlighted = true end
    function object:RegisterEvent(name) self.events = self.events or {}; self.events[name] = true end
    function object:SetScript(name, handler) self.scripts[name] = handler end
    function object:CreateTexture()
        local texture = newObject()
        texture.parent = self
        return texture
    end
    function object:CreateFontString()
        local text = newObject()
        text.parent = self
        return text
    end
    return object
end

local realPrint = print

local function setup(options)
    options = options or {}
    frames, objects, output = {}, {}, {}
    UISpecialFrames = {}
    ChatFontNormal = {}
    SlashCmdList = {}
    KrustQuestExport = nil
    completedIds = options.completed or { 783, 7, 62, 7, 176 }
    questEntries = options.quests or {
        { title = "Elwynn Forest", isHeader = true, isCollapsed = true },
        { title = "Lost Necklace", questID = 60 },
        { title = "Westfall", isHeader = true, isCollapsed = false },
        { title = "Westfall Watch", questID = 184 },
        { title = "No id quest" },
    }

    UIParent = newObject()
    function CreateFrame(frameType, name, parent, template)
        local frame = newObject()
        frame.frameType, frame.name, frame.parent, frame.template = frameType, name, parent, template
        if name then _G[name] = frame end
        frames[#frames + 1] = frame
        return frame
    end
    function print(message) output[#output + 1] = message end
    function UnitName() return "Krustur" end
    function GetRealmName() return "Firemaw" end
    function UnitFactionGroup() return "Alliance", "Alliance" end
    function UnitRace() return "Human", "Human" end
    function UnitClass() return "Warrior", "WARRIOR" end
    function UnitLevel() return 23 end
    function date() return "2025-12-06 20:00" end

    local function visibleEntries()
        local visible, hidden = {}, false
        for _, entry in ipairs(questEntries) do
            if entry.isHeader then
                hidden = entry.isCollapsed
                visible[#visible + 1] = entry
            elseif not hidden then
                visible[#visible + 1] = entry
            end
        end
        return visible
    end
    local function expandHeader(index)
        local entry = visibleEntries()[index]
        if entry and entry.isHeader then entry.isCollapsed = false end
    end
    local function collapseHeader(index)
        local entry = visibleEntries()[index]
        if entry and entry.isHeader then entry.isCollapsed = true end
    end

    C_QuestLog, GetQuestsCompleted, GetNumQuestLogEntries, GetQuestLogTitle = nil, nil, nil, nil
    ExpandQuestHeader, CollapseQuestHeader, QueryQuestsCompleted = nil, nil, nil
    if options.classic then
        function GetQuestsCompleted()
            local set = {}
            for _, id in ipairs(completedIds) do set[id] = true end
            return set
        end
        function GetNumQuestLogEntries() return #visibleEntries() end
        function GetQuestLogTitle(index)
            local entry = visibleEntries()[index]
            if not entry then return end
            if entry.isHeader then
                return entry.title, nil, nil, 1, entry.isCollapsed and 1 or 0
            end
            return entry.title, 10, nil, 0, 0, 0, 1, entry.questID
        end
        ExpandQuestHeader, CollapseQuestHeader = expandHeader, collapseHeader
        function QueryQuestsCompleted() output[#output + 1] = "queried" end
    else
        C_QuestLog = {
            GetAllCompletedQuestIDs = function() return completedIds end,
            GetNumQuestLogEntries = function() return #visibleEntries() end,
            GetInfo = function(index) return visibleEntries()[index] end,
            ExpandQuestHeader = expandHeader,
            CollapseQuestHeader = collapseHeader,
        }
    end

    assert(loadfile("addons/KrustQuestExport/KrustQuestExport.lua"))("KrustQuestExport")
end

local function expectEqual(actual, expected, message)
    if actual ~= expected then
        error(string.format("%s: expected %s but got %s", message, tostring(expected), tostring(actual)), 2)
    end
end

local function contains(text, needle)
    return text:find(needle, 1, true) ~= nil
end

-- Modern API: text content, dedupe and sorting, collapsed headers.
setup()
expectEqual(KrustQuestExport.addonName, "KrustQuestExport", "addon name")
local text, completedCount, activeCount = KrustQuestExport.buildExportText()
expectEqual(completedCount, 4, "completed count after dedupe")
expectEqual(activeCount, 2, "active count")
assert(contains(text, "# KrustQuestExport v1\n"), "header line")
assert(contains(text, "\ncharacter=Krustur-Firemaw\n"), "character line")
assert(contains(text, "\nlevel=23\n"), "level line")
assert(contains(text, "\nfaction=Alliance\n"), "faction line")
assert(contains(text, "\nrace=Human\n"), "race line")
assert(contains(text, "\nclass=Warrior\n"), "class line")
assert(contains(text, "\ndate=2025-12-06 20:00\n"), "date line")
assert(contains(text, "\ncompleted=7,62,176,783\n"), "completed ids are sorted and unique")
assert(contains(text, "\nactive=60,184"), "active ids include quests under collapsed headers")
expectEqual(questEntries[1].isCollapsed, true, "collapsed header restored")

-- Slash command opens the window and fills the edit box.
assert(SlashCmdList.KRUSTQUESTEXPORT, "slash handler registered")
expectEqual(SLASH_KRUSTQUESTEXPORT1, "/kqe", "primary slash command")
SlashCmdList.KRUSTQUESTEXPORT("")
local window = KrustQuestExportWindow
assert(window and window.shown, "window shown after /kqe")
expectEqual(UISpecialFrames[1], "KrustQuestExportWindow", "window closes with escape")
local editBox = KrustQuestExportEditBox
assert(editBox, "edit box created")
expectEqual(editBox.multiLine, true, "multi-line edit box")
expectEqual(editBox.autoFocus, false, "no auto focus")
assert(contains(editBox.text, "completed=7,62,176,783"), "edit box holds export text")
expectEqual(editBox.cursor, 0, "cursor reset to start")
expectEqual(KrustQuestExportScrollFrame.scrollChild, editBox, "edit box is the scroll child")

-- Select All focuses and highlights the text.
local selectButton
for _, frame in ipairs(frames) do
    if frame.frameType == "Button" and frame.text == "Select All" then selectButton = frame end
end
assert(selectButton, "select all button exists")
selectButton.scripts.OnClick()
expectEqual(editBox.focused, true, "select all focuses the box")
expectEqual(editBox.highlighted, true, "select all highlights the text")
editBox.scripts.OnEscapePressed(editBox)
expectEqual(editBox.focused, false, "escape clears focus")

-- Refresh picks up new data.
completedIds[#completedIds + 1] = 9000
local refreshButton
for _, frame in ipairs(frames) do
    if frame.frameType == "Button" and frame.text == "Refresh" then refreshButton = frame end
end
refreshButton.scripts.OnClick()
assert(contains(editBox.text, "completed=7,62,176,783,9000"), "refresh rebuilds the text")
assert(contains(editBox.text, "completedCount=5"), "refresh updates counts")

-- Toggle hides and shows.
SlashCmdList.KRUSTQUESTEXPORT("toggle")
expectEqual(window.shown, false, "toggle hides")
SlashCmdList.KRUSTQUESTEXPORT("show")
expectEqual(window.shown, true, "show shows")
SlashCmdList.KRUSTQUESTEXPORT("hide")
expectEqual(window.shown, false, "hide hides")
SlashCmdList.KRUSTQUESTEXPORT("bogus")
assert(contains(output[#output], "usage"), "unknown command prints usage")

-- Login event prints a hint and only registers known-safe events.
local eventFrame = frames[1]
assert(eventFrame.events["PLAYER_LOGIN"], "registers PLAYER_LOGIN")
local eventCount = 0
for _ in pairs(eventFrame.events) do eventCount = eventCount + 1 end
expectEqual(eventCount, 1, "no other events registered")
eventFrame.scripts.OnEvent(eventFrame, "PLAYER_LOGIN")
assert(contains(output[#output], "/kqe"), "login message mentions the slash command")

-- Classic API fallbacks.
setup({ classic = true })
text, completedCount, activeCount = KrustQuestExport.buildExportText()
expectEqual(completedCount, 4, "classic completed count")
expectEqual(activeCount, 2, "classic active count")
assert(contains(text, "\ncompleted=7,62,176,783\n"), "classic completed list")
assert(contains(text, "\nactive=60,184"), "classic active list")
frames[1].scripts.OnEvent(frames[1], "PLAYER_LOGIN")
expectEqual(output[1], "queried", "classic clients query completed quests on login")

-- No quest APIs at all still produces a valid export.
setup({ classic = true })
GetQuestsCompleted, GetNumQuestLogEntries, GetQuestLogTitle = nil, nil, nil
text, completedCount, activeCount = KrustQuestExport.buildExportText()
expectEqual(completedCount, 0, "no api completed count")
expectEqual(activeCount, 0, "no api active count")
assert(contains(text, "\ncompleted=\n"), "empty completed line")
assert(text:sub(-7) == "active=", "empty active line")

print = realPrint
print("KrustQuestExport tests passed")
