#Requires -Version 5.1
<#
.SYNOPSIS
Offline tests for Export-ForeverQuests.ps1. Run with: pwsh -NoProfile -File tools/tests.ps1
#>
$ErrorActionPreference = 'Stop'
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("krust-tests-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempRoot | Out-Null

. (Join-Path $PSScriptRoot 'Export-ForeverQuests.ps1') -OutputDirectory (Join-Path $tempRoot 'out') -CacheDirectory (Join-Path $tempRoot 'cache')

$script:Failures = 0
$script:Passed = 0
function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    if ("$Expected" -ne "$Actual") {
        $script:Failures++
        Write-Host "FAIL: $Message - expected '$Expected' but got '$Actual'" -ForegroundColor Red
    } else { $script:Passed++ }
}
function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { $script:Failures++; Write-Host "FAIL: $Message" -ForegroundColor Red } else { $script:Passed++ }
}

# --- Lua parser -------------------------------------------------------------------------------

$symbols = New-Object 'System.Collections.Generic.Dictionary[string, object]'
$symbols['questKeys.name'] = [long]1
$symbols['questKeys.zoneOrSort'] = [long]17
$symbols['zoneIDs.MOUNT_HYJAL'] = [long]616
$symbols['raceIDs.NIGHT_ELF'] = [long]8
$symbols['raceIDs.SKYBORNE_ALLIANCE'] = [long]4294967296

$lua = @'
-- leading comment
local x = 1
function ForeverBaseQuest:Load()
  --[[ block
  comment ]]
  return {
    [90001] = {
      [questKeys.name] = "Kim\"jael's \"Missing\" Equipment", -- trailing comment
      [questKeys.zoneOrSort] = zoneIDs.MOUNT_HYJAL,
      requiredRaces = raceIDs.NIGHT_ELF + raceIDs.SKYBORNE_ALLIANCE,
      negative = -1,
      hex = 0x10,
      flt = 1.5,
      long = [[multi
line]],
      call = l10n("Some text"),
      ref = Questie.ICON_TYPE_OBJECT,
      concat = "a" .. "b",
      nested = { {1, 2}, {3, nil, 5}, "s" },
      flag = true; other = false,
      paren = (2 + 3),
    },
    [90002] = { 'single', nil, "third" },
  }
end
'@
$parser = New-Object KrustForever.LuaParser($lua, $symbols)
$start = [KrustForever.LuaParser]::FindTableStart($lua, 'return', $lua.IndexOf(':Load()'))
$table = $parser.ParseTableAt($start)
Assert-Equal 2 $table.Count 'parser: top-level entry count'
$q = $table.Get(90001)
Assert-Equal 'Kim"jael''s "Missing" Equipment' $q.Get(1) 'parser: escaped quotes in string'
Assert-Equal 616 $q.Get(17) 'parser: symbol lookup via zoneIDs'
Assert-Equal (8 + 4294967296) $q.Get('requiredRaces') 'parser: addition of race masks'
Assert-Equal -1 $q.Get('negative') 'parser: unary minus'
Assert-Equal 16 $q.Get('hex') 'parser: hex literal'
Assert-Equal 1.5 $q.Get('flt') 'parser: float literal'
Assert-Equal "multi`nline" $q.Get('long') 'parser: long bracket string'
Assert-True ($q.Get('call') -is [KrustForever.LuaRef]) 'parser: function call yields LuaRef'
Assert-Equal 'Questie.ICON_TYPE_OBJECT' $q.Get('ref').Path 'parser: unresolved identifier path'
Assert-Equal 'ab' $q.Get('concat') 'parser: string concatenation'
Assert-Equal 5 $q.Get('nested').Get(2).Get(3) 'parser: nil keeps positional index'
Assert-Equal 's' $q.Get('nested').Get(3) 'parser: positional after nested tables'
Assert-Equal $true $q.Get('flag') 'parser: boolean true with ; separator'
Assert-Equal 5 $q.Get('paren') 'parser: parenthesised expression'
Assert-Equal 'third' $table.Get(90002).Get(3) 'parser: single quoted string and nil hole'
Assert-True ($parser.Unresolved.Contains('Questie.ICON_TYPE_OBJECT')) 'parser: unresolved symbol recorded'
Assert-True (-not $parser.Unresolved.Contains('l10n()')) 'parser: calls are not reported as unresolved'

$positional = 'QuestieDB.questData = [[return {
[1] = {"Name",nil,nil,1,2,77,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,-61},
}]]'
$posTable = (New-Object KrustForever.LuaParser($positional, $null)).ParseTableAt([KrustForever.LuaParser]::FindTableStart($positional, 'QuestieDB.questData = [[return', 0))
Assert-Equal 'Name' $posTable.Get(1).Get(1) 'parser: positional base row name'
Assert-Equal 1 $posTable.Get(1).Get(4) 'parser: positional requiredLevel'
Assert-Equal -61 $posTable.Get(1).Get(17) 'parser: positional negative sort key'

# --- Masks and helpers ------------------------------------------------------------------------

Assert-Equal 'Alliance' (Get-SideFromRaceMask -Mask 4294967373) 'side: alliance mask with skyborne bit'
Assert-Equal 'Horde' (Get-SideFromRaceMask -Mask 178) 'side: horde mask'
Assert-Equal 'Both' (Get-SideFromRaceMask -Mask 0) 'side: zero mask'
Assert-Equal 'Both' (Get-SideFromRaceMask -Mask (77 + 178)) 'side: both factions'
Assert-Equal 'Warrior/Paladin' (Get-ClassNamesFromMask -Mask 3) 'classes: warrior and paladin'
Assert-Equal 'Druid' (Get-ClassNamesFromMask -Mask 1024) 'classes: druid'
Assert-Equal '' (Get-ClassNamesFromMask -Mask 0) 'classes: none means all'
Assert-Equal '' (Get-ClassNamesFromMask -Mask 2047) 'classes: all classes collapse to blank'
Assert-Equal 'Mount Hyjal' (ConvertTo-TitleCase 'MOUNT_HYJAL') 'title case from enum symbol'

# --- XP scaling -------------------------------------------------------------------------------

Assert-Equal 880 (Get-ScaledQuestXp -BaseXp 880 -QuestLevel 11 -PlayerLevel 11) 'xp: full at quest level'
Assert-Equal 880 (Get-ScaledQuestXp -BaseXp 880 -QuestLevel 11 -PlayerLevel 16) 'xp: full at quest level + 5'
Assert-Equal 700 (Get-ScaledQuestXp -BaseXp 880 -QuestLevel 11 -PlayerLevel 17) 'xp: 80% at quest level + 6'
Assert-Equal 90 (Get-ScaledQuestXp -BaseXp 880 -QuestLevel 11 -PlayerLevel 23) 'xp: 10% floor far above quest level'
Assert-Equal 475 (Get-ScaledQuestXp -BaseXp 475 -QuestLevel 7 -PlayerLevel 3) 'xp: lower level player gets full xp'
Assert-Equal 560 (Get-ScaledQuestXp -BaseXp 560 -QuestLevel -1 -PlayerLevel 40) 'xp: scaling quests use player level'
Assert-Equal 0 (Get-ScaledQuestXp -BaseXp 0 -QuestLevel 10 -PlayerLevel 10) 'xp: no base xp'
Assert-Equal 1050 (Get-ScaledQuestXp -BaseXp 1300 -QuestLevel 20 -PlayerLevel 26) 'xp: rounds to 50 above 1000'
Assert-True (Test-QuestGivesFullXp -QuestLevel 20 -PlayerLevel 25) 'full xp: level + 5'
Assert-True (-not (Test-QuestGivesFullXp -QuestLevel 20 -PlayerLevel 26)) 'full xp: level + 6 is reduced'

# --- Completed file ---------------------------------------------------------------------------

$completedPath = Join-Path $tempRoot 'export.txt'
@"
# KrustQuestExport v1
character=Krustur-Firemaw
level=23
faction=Alliance
class=Warrior
completed=783, 7,33
active=1,2
"@ | Set-Content -LiteralPath $completedPath
$info = Read-CompletedFile -Path $completedPath
Assert-Equal 3 $info.Completed.Count 'completed file: completed ids'
Assert-True ($info.Completed.Contains(33)) 'completed file: parses ids with spaces'
Assert-Equal 2 $info.Active.Count 'completed file: active ids'
Assert-Equal 23 $info.Level 'completed file: level'
Assert-Equal 'Alliance' $info.Faction 'completed file: faction'
Assert-Equal 'Warrior' $info.Class 'completed file: class'
$barePath = Join-Path $tempRoot 'bare.txt'
'5, 6 7' | Set-Content -LiteralPath $barePath
Assert-Equal 3 (Read-CompletedFile -Path $barePath).Completed.Count 'completed file: bare number list'

# --- Wowhead fixtures -------------------------------------------------------------------------

$landing = @'
<script>var filterStuff = 1; Filter.init({"categories":[{"name":"Eastern Kingdoms","url":"eastern-kingdoms","categories":[{"id":12,"name":"Elwynn Forest","url":"elwynn-forest"},{"id":1,"name":"Dun Morogh","url":"dun-morogh"}]},{"name":"Kalimdor","url":"kalimdor","categories":[{"id":616,"name":"Mount Hyjal","url":"mount-hyjal"}]}],"other":"x"}, {});</script>
'@
$zones = @(Get-WowheadZoneTree -Html $landing)
Assert-Equal 3 $zones.Count 'wowhead: zone leaves'
Assert-Equal 'eastern-kingdoms' $zones[0].ContinentSlug 'wowhead: continent slug'
Assert-True (($zones | Where-Object { $_.Name -eq 'Mount Hyjal' }).ZoneId -eq 616) 'wowhead: forever zone id'

$listing = @'
<script>
new Listview({template: 'quest', id: 'quests', name: LANG.tab_quests, tabsGroup: 1, parent: 'lv-generic', data: [{"category":12,"category2":0,"id":62,"level":7,"money":90,"name":"The Fargodeep Mine","reqlevel":5,"side":1,"xp":475},{"category":12,"category2":0,"id":9999,"level":10,"name":"Rock &amp; Roll \"Quoted\"","reqlevel":8,"side":3,"xp":null,"reqclass":3}]});
</script>
'@
$listview = ConvertFrom-WowheadListview -Html $listing
Assert-True $listview.Found 'wowhead: listview found'
Assert-Equal $false $listview.Truncated 'wowhead: not truncated'
Assert-Equal 2 $listview.Rows.Count 'wowhead: row count'
$row = ConvertFrom-WowheadRow -Row $listview.Rows[1] -Zone 'Elwynn Forest' -Category 'Eastern Kingdoms' -ZoneId 12
Assert-Equal 'Rock & Roll "Quoted"' $row.Name 'wowhead: html decoded name'
Assert-Equal 'Both' $row.Side 'wowhead: side 3 is both'
Assert-Equal 'Warrior/Paladin' $row.Classes 'wowhead: reqclass mask'
Assert-True ($null -eq $row.XP) 'wowhead: null xp stays empty'
$row0 = ConvertFrom-WowheadRow -Row $listview.Rows[0] -Zone 'Elwynn Forest' -Category 'Eastern Kingdoms' -ZoneId 12
Assert-Equal 'Alliance' $row0.Side 'wowhead: side 1 is alliance'
Assert-Equal 475 $row0.XP 'wowhead: xp'
$truncated = $listing -replace "id: 'quests',", "id: 'quests', _truncated: 1,"
Assert-Equal $true (ConvertFrom-WowheadListview -Html $truncated).Truncated 'wowhead: truncated flag detected'

# --- Summaries --------------------------------------------------------------------------------

function New-TestQuest {
    param([int]$Id, [string]$Zone, [int]$Level, [int]$Required, [int]$Xp, [string]$Side = 'Both', [string]$Classes = '', [bool]$Repeatable = $false, [string]$Category = 'Eastern Kingdoms')
    $q = New-QuestRecord -Id $Id
    $q.Name = "Quest $Id"; $q.Zone = $Zone; $q.Category = $Category; $q.QuestLevel = $Level; $q.RequiredLevel = $Required
    $q.XP = $Xp; $q.Side = $Side; $q.Classes = $Classes; $q.Repeatable = $Repeatable
    return $q
}
$all = @(
    (New-TestQuest 1 'Elwynn Forest' 5 1 100),
    (New-TestQuest 2 'Elwynn Forest' 10 5 400),
    (New-TestQuest 3 'Elwynn Forest' 20 15 1300 -Side 'Horde'),
    (New-TestQuest 4 'Westfall' 15 10 800 -Classes 'Warlock'),
    (New-TestQuest 5 'Westfall' 17 12 900),
    (New-TestQuest 6 'Stormwind City' 1 1 0 -Category 'Events' -Repeatable $true)
)
$script:PlayerLevel = 12
$selected = @(Select-Quests -Quests $all -Faction 'Alliance' -Class 'Warrior' -Completed @{ Completed = [System.Collections.Generic.HashSet[int]]@(1); Active = [System.Collections.Generic.HashSet[int]]@(2) })
Assert-Equal 4 $selected.Count 'select: faction and class filters applied'
Assert-Equal 'Completed' ($selected | Where-Object QuestId -eq 1).Status 'select: completed status'
Assert-Equal 'Active' ($selected | Where-Object QuestId -eq 2).Status 'select: active status'
Assert-Equal 400 ($selected | Where-Object QuestId -eq 2).XpAtLevel 'select: xp at level'
Assert-Equal 60 ($selected | Where-Object QuestId -eq 1).XpAtLevel 'select: reduced xp at level 12 for level 5 quest'

$nonRepeatable = @($selected | Where-Object { -not $_.Repeatable })
$zoneSummary = @(Get-ZoneSummary -Quests $nonRepeatable -PlayerLevel 12)
$elwynn = $zoneSummary | Where-Object Zone -eq 'Elwynn Forest'
Assert-Equal 2 $elwynn.Quests 'zones: quest count excludes filtered quests'
Assert-Equal 5 $elwynn.MinLevel 'zones: min level'
Assert-Equal 10 $elwynn.MaxLevel 'zones: max level'
Assert-Equal 1 $elwynn.Completed 'zones: completed count'
Assert-Equal 500 $elwynn.XP 'zones: total xp'
Assert-Equal 400 $elwynn.RemainingXP 'zones: remaining xp'
Assert-Equal 1 $elwynn.AvailableNow 'zones: available now'
Assert-Equal 400 $elwynn.XpNow 'zones: xp now'
$westfall = $zoneSummary | Where-Object Zone -eq 'Westfall'
Assert-Equal 1 $westfall.Quests 'zones: class filtered quest removed'
Assert-Equal 1 $westfall.AvailableNow 'zones: required level 12 is available at 12'

$zoneLevels = @(Get-ZoneLevelSummary -Quests $nonRepeatable -PlayerLevel 12)
Assert-Equal 3 $zoneLevels.Count 'zone levels: one row per zone and level'
Assert-Equal 'Elwynn Forest' $zoneLevels[0].Zone 'zone levels: sorted by category, zone, level'
Assert-Equal 5 $zoneLevels[0].QuestLevel 'zone levels: first level'

$levels = @(Get-LevelSummary -Quests $selected)
$level12 = @($levels | Where-Object Level -eq 12)
Assert-Equal 2 $level12.Count 'levels: zones ranked for level 12'
Assert-Equal 'Elwynn Forest' $level12[0].Zone 'levels: rank 1 by quest count'
Assert-Equal 1 $level12[0].Quests 'levels: completed quest excluded'
Assert-Equal 0 @($levels | Where-Object Category -eq 'Events').Count 'levels: non-zone categories excluded'
Assert-Equal 1 @($levels | Where-Object { $_.Level -eq 15 -and $_.Zone -eq 'Elwynn Forest' }).Count 'levels: level 10 quest still listed at level 15'
Assert-Equal 0 @($levels | Where-Object { $_.Level -eq 16 -and $_.Zone -eq 'Elwynn Forest' }).Count 'levels: level 10 quest no longer listed at level 16'
Assert-Equal 7 (Get-Median @(3, 7, 9)) 'median: odd count'
Assert-Equal 5 (Get-Median @(3, 7)) 'median: even count rounds'

# --- Writers ----------------------------------------------------------------------------------

$csvPath = Join-Path $tempRoot 'test.csv'
Write-CsvTable -Path $csvPath -Rows $zoneSummary -Delimiter ';'
$csvLines = Get-Content -LiteralPath $csvPath
Assert-True ($csvLines[0] -like '"Category";"Zone";*') 'csv: custom delimiter'
Assert-Equal 3 $csvLines.Count 'csv: header plus two rows'

Assert-Equal 'A' (ConvertTo-ColumnName 1) 'xlsx: column A'
Assert-Equal 'Z' (ConvertTo-ColumnName 26) 'xlsx: column Z'
Assert-Equal 'AA' (ConvertTo-ColumnName 27) 'xlsx: column AA'
$xlsxPath = Join-Path $tempRoot 'test.xlsx'
$sheetRows = @([pscustomobject]@{ Name = 'A & B <c>'; Count = 3; Flag = $true; Empty = $null }, [pscustomobject]@{ Name = 'Second'; Count = 1.5; Flag = $false; Empty = 'x' })
Write-XlsxWorkbook -Path $xlsxPath -Sheets ([ordered]@{ 'Zones' = $sheetRows; 'Empty sheet' = @() })
Assert-True (Test-Path -LiteralPath $xlsxPath) 'xlsx: file written'
Add-Type -AssemblyName System.IO.Compression.FileSystem | Out-Null
$zip = [System.IO.Compression.ZipFile]::OpenRead($xlsxPath)
try {
    $entries = @($zip.Entries | ForEach-Object { $_.FullName })
    Assert-True ($entries -contains 'xl/worksheets/sheet1.xml') 'xlsx: sheet1 present'
    Assert-True ($entries -contains 'xl/worksheets/sheet2.xml') 'xlsx: sheet2 present'
    Assert-True ($entries -contains '[Content_Types].xml') 'xlsx: content types present'
    $reader = New-Object System.IO.StreamReader($zip.GetEntry('xl/worksheets/sheet1.xml').Open())
    $sheetXml = $reader.ReadToEnd(); $reader.Dispose()
    Assert-True ($sheetXml.Contains('A &amp; B &lt;c&gt;')) 'xlsx: text escaped'
    Assert-True ($sheetXml.Contains('<c r="B2"><v>3</v></c>')) 'xlsx: numeric cell'
    Assert-True ($sheetXml.Contains('<c r="C2" t="b"><v>1</v></c>')) 'xlsx: boolean cell'
    Assert-True ($sheetXml.Contains('<v>1.5</v>')) 'xlsx: decimal uses invariant culture'
    Assert-True ($sheetXml.Contains('<autoFilter ref="A1:D3"/>')) 'xlsx: autofilter range'
    [xml]$parsed = $sheetXml
    Assert-Equal 3 $parsed.worksheet.sheetData.row.Count 'xlsx: header plus two rows'
    $reader = New-Object System.IO.StreamReader($zip.GetEntry('xl/workbook.xml').Open())
    $workbookXml = $reader.ReadToEnd(); $reader.Dispose()
    Assert-True ($workbookXml.Contains('<sheet name="Empty sheet" sheetId="2"')) 'xlsx: sheet names'
} finally { $zip.Dispose() }

# --- Questie zone lookups from a fixture -----------------------------------------------------

$zonesFixture = @'
l10n.continentLookup = { [1] = "Eastern Kingdoms", [2] = "Kalimdor", [9] = "Dungeons", [11] = "Class" }
l10n.zoneLookup = {
    [0] = { [12] = "Elwynn Forest", [1519] = "Stormwind City" },
    [1] = { [616] = "Mount Hyjal" },
    [409] = { [2717] = "Molten Core" },
}
local dungeons = { [1977] = "Zul'Gurub" }
l10n.zoneCategoryLookup = {
    [1] = l10n.zoneLookup[0],
    [2] = l10n.zoneLookup[1],
    [9] = dungeons,
    [11] = { [-61] = "Warlock" },
}
'@
$categoriesFixture = 'l10n.questCategoryLookup = { [-1] = "Epic", [-61] = "Warlock", [-666] = "Camping" }'
$enumFixture = 'constants.zoneIDs = { ELWYNN_FOREST = 12, RIVERGLADES = 16591, ZUL_GURUB = 1977 }'
$enumTable = Get-LuaTableFromText -Text $enumFixture -Marker 'constants.zoneIDs ='
$zoneInfo = Get-QuestieZoneInfo -ZonesText $zonesFixture -CategoriesText $categoriesFixture -ZoneIdTable $enumTable
Assert-Equal 'Elwynn Forest' $zoneInfo.Names[12] 'zone info: name via category lookup reference'
Assert-Equal 'Eastern Kingdoms' $zoneInfo.Categories[12] 'zone info: category via continent lookup'
Assert-Equal 'Kalimdor' $zoneInfo.Categories[616] 'zone info: kalimdor category'
Assert-Equal 'Molten Core' $zoneInfo.Names[2717] 'zone info: instance map fallback name'
Assert-Equal 'Instances' $zoneInfo.Categories[2717] 'zone info: instance map fallback category'
Assert-Equal 'Class' $zoneInfo.Categories[-61] 'zone info: class sort category'
Assert-Equal 'Camping' $zoneInfo.Names[-666] 'zone info: quest category name'
Assert-Equal 'Other' $zoneInfo.Categories[-666] 'zone info: unknown sort category is Other'
Assert-Equal 'Riverglades' $zoneInfo.Names[16591] 'zone info: enum title case fallback'
Assert-Equal 'Zul Gurub' $zoneInfo.Names[1977] 'zone info: unresolvable local table falls back to the enum name'

Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
if ($script:Failures -gt 0) {
    Write-Host "$script:Failures test(s) failed, $script:Passed passed." -ForegroundColor Red
    exit 1
}
Write-Host "Export-ForeverQuests tests passed ($script:Passed assertions)." -ForegroundColor Green
