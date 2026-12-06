# Export-ForeverQuests.ps1

Builds a table of every World of Warcraft: Forever quest grouped by zone and level, so you can see
which zones have quests for your level, how many there are and how much XP they are worth.

Requirements: Windows PowerShell 5.1 (built into Windows) or PowerShell 7. No modules, no Excel.

## Quick start

```powershell
cd tools
.\Export-ForeverQuests.ps1
```

If PowerShell refuses to run scripts, start it with `powershell -ExecutionPolicy Bypass` or run
`Unblock-File .\Export-ForeverQuests.ps1` once.

The first run downloads the Questie database files for Forever from GitHub into `tools\cache`
(a few MB). Later runs reuse the cache; pass `-Refresh` to download again.

## Output

Written to `tools\output` (change with `-OutputDirectory`):

| File | Contents |
| --- | --- |
| `forever-quests.xlsx` | All tables below as worksheets, with frozen headers and filters. |
| `zones.csv` | One row per zone: quest count, min/median/max quest level, total XP. With a level: how many quests you can pick up now, how many still give full XP and their XP at your level. |
| `zone-levels.csv` | One row per zone and quest level: quest count and XP. Shows exactly which levels a zone covers. |
| `levels.csv` | For each level 1-60, the zones ranked by number of quests that are available at that level and still give full XP (quest level + 5 or higher). Look up your level to see where to go. |
| `quests.csv` | Every quest: id, name, category, zone, quest level, required level, side, classes, repeatable, XP. |

Repeatable quests are listed in `quests.csv` but excluded from the summaries unless you pass
`-IncludeRepeatable`. Class, profession, event and battleground "zones" are included in the
tables but not in the per-level ranking.

CSV files use your Windows list separator (`;` in Swedish locales) so Excel opens them directly.
Use `-Delimiter ','` to override.

## Your character

```powershell
.\Export-ForeverQuests.ps1 -PlayerLevel 23 -Faction Alliance -Class Warrior
```

- `-Faction` keeps quests available to Alliance or Horde (plus neutral quests).
- `-Class` keeps quests available to everyone plus class quests for that class.
- `-PlayerLevel` adds `XpAtLevel` (quest XP scaled down when you outlevel the quest by more than 5
  levels) and the `AvailableNow`, `FullXpNow` and `XpNow` zone columns. The script also prints
  the ten best zones for that level.

### Completed quests from the game

Install the `KrustQuestExport` addon, type `/kqe` in game, click **Select All**, press Ctrl+C and
paste the text into a file. Then:

```powershell
.\Export-ForeverQuests.ps1 -CompletedFile ..\my-quests.txt
```

Completed quests get `Status=Completed` (quests in your log get `Active`), the `Completed`,
`Remaining` and `RemainingXP` columns reflect them, and `-PlayerLevel`, `-Faction` and `-Class`
default to the values in the file.

## Data sources

- `-Source Questie` (default): the [Questie](https://github.com/Questie/QuestieDB) Forever database.
  The script downloads the base database, the Forever delta, trace corrections and authored fixes,
  merges them in the same order Questie does and joins quest XP from Questie's QuestXP tables.
  Quests missing from Questie's XP tables have an empty `XP` cell.
- `-Source Wowhead`: scrapes <https://www.wowhead.com/forever/quests> one zone page at a time with
  `-DelaySeconds` (default 3) between requests and caches each page. Wowhead blocks clients that
  look automated, so expect 403 errors occasionally; wait and re-run, the cache resumes where it
  stopped. Zone listings capped by Wowhead are reported with a warning.

## Tests

```powershell
pwsh -NoProfile -File .\tests.ps1
```

The tests run offline with fixtures and cover the embedded Lua parser, Wowhead page parsing,
XP scaling, the export-file reader, summaries and the XLSX writer.
