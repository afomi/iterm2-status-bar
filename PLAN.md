# iterm2-status-bar plan

A menu bar app that puts a sidebar (or a tab shelf) on each screen listing its iTerm2 sessions, their state, and their dev-server ports.

Tasks live in [GitHub Issues](https://github.com/afomi/iterm2-status-bar/issues).
Each one is a user story with at least one test in `Tests/iTermSidebarTests/SidebarTests.swift`.
Issues waiting on Ryan carry [`needs-ryan`](https://github.com/afomi/iterm2-status-bar/issues?q=is%3Aopen+label%3Aneeds-ryan).

## Authoritative docs

- [README.md](README.md): what it does, install, build, file map
- [DESIGN.md](DESIGN.md): behavior rules and why (ports, marks, tabs, keeping windows clear)
- [CRC.md](CRC.md): classes and how they collaborate

## Now

Walk through https://github.com/afomi/iterm2-status-bar/issues/5: the empty-screen, timeout and row-click changes, checked by hand in the running app.
