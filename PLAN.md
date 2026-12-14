# iterm2-status-bar plan

A menu bar app that puts a sidebar (or a tab shelf) on each screen listing its iTerm2 sessions, their state, and their dev-server ports.

Tasks are tracked here. Each one is a scenario with at least one test in `Tests/iTermSidebarTests/SidebarTests.swift`.

## Authoritative docs

- [README.md](README.md): what it does, install, build, file map
- [DESIGN.md](DESIGN.md): behavior rules and why (ports, marks, tabs, keeping windows clear)
- [CRC.md](CRC.md): classes and how they collaborate

## Now

Check the 2026-11-03 changes in the running app.
They are committed, pass `swift test`, and are in the build launched 2026-12-13, but haven't been checked by hand yet.
To relaunch: `kill $(lsof -t "$HOME/Library/Application Support/iTermSidebar/instance.lock"); open iTermSidebar.app`.

- A monitor with no iTerm windows shows no sidebar, and windows there use the full width.
- Port badges still appear (`lsof` now runs with `-w` and a 5s limit).
- Clicking a row still raises its window, and a pinned `+` row still opens one.

After that, watch the list for windows that lose width on each drag (first item under Next).

## Done

- A screen with no iTerm sessions shows no sidebar, even when pins are unopened. Test: `screenWithoutSessionsHasNoSidebar`.
- A hung iTerm2 or `lsof` cannot freeze the sidebar: AppleScript and subprocesses are time-bounded. Test: `hungCommandIsTerminated`.
- A window dragged under the top shelf keeps its height. Test: the `dragToTop` case in the clamp tests.
- A window raised during a refresh can't crash the sidebar: windows are read by id and a repeated id is dropped. Test: `dropsRepeatedWindowIds`.
- Menu bar → **Set Windows to 100 Columns** makes every iTerm window 100 columns wide and keeps its rows. Confirmed in the running app 2026-12-13. Test: `columnsScriptSetsEachWindowById`.

## Next

- **Try "Use Claude's Own Status" (menu bar, off by default).**
  Claude rows take their dot from `~/.claude/sessions/<pid>.json` (`busy` is working; `idle` and `shell` are not), matched to the window by tty.
  Rows with no matching file, and all Grok and Codex rows, keep iTerm's `is processing`.
  Code is in `ClaudeStatus.swift`. Tests: `readsClaudeSessionRecord`, `mapsPidsToTerminals`, `claudeStatusDecidesClaudeRowsOnly`.
  Check that a long silent tool call stays yellow (working) and a turn that finishes off to the side turns blue (needs review), then decide whether to keep it, make it the default, or remove it.
  The file format is undocumented, so it may change with a Claude Code update.
- **Dragging to the right edge keeps the window's width.**
  A move is trimmed when the window's right edge lands within 8pt of the list's outer edge (`Geometry.swift`, `clampedFrame`).
  If macOS snaps a dragged window flush right, it could narrow on each drag, the way the shelf used to cost height.
  Confirm in the real app first; if it happens, ignore moves for the list too, since zoom and tiling also send a resize.
- **Pins with no iTerm windows open.**
  With zero windows anywhere, no sidebar shows, so pins can't be reached.
  Decide whether the main display should keep a sidebar for pins in that one case.
