# wow-krust

Krust addons and tools for WoW Forever.

| Folder | What it is |
| --- | --- |
| `addons/Krust` | XP progress display with rested marker, ETA and a grouped quest list window. |
| `addons/KrustQuestExport` | Opens a window with copyable text listing your completed and active quest IDs (`/kqe`). |
| `tools/Export-ForeverQuests.ps1` | PowerShell script that builds CSV/XLSX tables of every WoW Forever quest grouped by zone and level. |

## Install addons to WoW Forever (Windows)

1. Open `install-wow-forever.bat`.
2. Set `WOW_FOREVER_PATH` at the top to your active WoW Forever install path.
3. Run `install-wow-forever.bat`.

The script copies every folder under `addons\` into `<WOW_FOREVER_PATH>\Interface\AddOns\`.

## Find out where to quest

1. Run `tools\Export-ForeverQuests.ps1` in PowerShell (see [tools/README.md](tools/README.md)).
   It downloads the Questie quest database for WoW Forever and writes `quests.csv`,
   `zone-levels.csv`, `zones.csv`, `levels.csv` and `forever-quests.xlsx` to `tools\output`.
2. In game, type `/kqe`, click **Select All**, press Ctrl+C and paste the text into a file
   such as `my-quests.txt`.
3. Run the script again with `-CompletedFile my-quests.txt`. Completed quests are marked,
   the "remaining" columns exclude them, and your level, faction and class are read from the file
   so the XP columns show what each zone is worth to you right now.

```powershell
cd tools
.\Export-ForeverQuests.ps1 -CompletedFile ..\my-quests.txt
```

## Tests

```sh
lua5.1 "addons/Krust/tests.lua"
lua5.1 addons/KrustQuestExport/tests.lua
pwsh -NoProfile -File tools/tests.ps1
```
