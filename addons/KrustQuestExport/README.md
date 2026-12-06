# Krust Quest Export

A tiny WoW: Forever addon (interface 16001) that shows a window with copyable text listing
the quest IDs your character has completed and the quests currently in your quest log.
Copy the text out of the game to track what you have done, or feed it to
`tools/Export-ForeverQuests.ps1 -CompletedFile` to see which quests remain in every zone.

## Usage

- `/kqe` (or `/krustexport`) toggles the window. `/kqe show` and `/kqe hide` also work.
- Click **Select All**, press Ctrl+C, then paste into a text file outside the game.
- Click **Refresh** after completing more quests; the text is also rebuilt every time the
  window opens.
- Press Escape to close the window. Drag it with the left mouse button to move it.

The text looks like this:

```text
# KrustQuestExport v1
character=Krustur-Firemaw
level=23
faction=Alliance
race=Human
class=Warrior
date=2025-12-06 20:00
completedCount=184
activeCount=12
completed=7,33,62,176,...
active=1,2,3,...
```

Completed quest IDs come from `C_QuestLog.GetAllCompletedQuestIDs()` (with a fallback to the
classic `GetQuestsCompleted()`); active quests come from the quest log, including quests under
collapsed headers. The addon stores nothing between sessions and registers only `PLAYER_LOGIN`.

## Tests

From the repository root:

```sh
lua5.1 addons/KrustQuestExport/tests.lua
```
