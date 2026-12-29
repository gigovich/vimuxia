# Changelog

Notable changes to Vimuxia. Versions follow [Semantic Versioning](https://semver.org/).

## [0.4.1] - 2026-12-29

### Changed

- Clicking a sidebar tab now focuses its terminal immediately. Keyboard navigation still previews
  the terminal until you press `Enter`.

## [0.4.0] - 2026-12-29

### Added

- Jump to machines, workspaces and tabs by the numbers on the right of the wider sidebar.
  Each digit moves the cursor immediately. `number_timeout_ms` sets the time between digits.
  Set `numbers = false` to disable numbered navigation.
- `p` in the changed files shows a GitHub pull request of the worktrees, or one that waits for your
  review. `C` and `K` show its open review comments, `S` sends them to an agent, and `P` publishes
  your annotations as a review.

### Changed

- Moving to a tab or clicking it shows the latest output at the bottom of the terminal preview.
  Press `Enter` to leave the sidebar and start typing in the terminal.
- `D` on a workspace line compares the folder of the workspace, and `D` on a tab line compares the
  folder of its terminal. Only the workspace line uses and saves the folder chosen with `f`.

### Fixed

- `Ctrl-\` then `m` opens the sidebar at the active tab even if you pause between keys or keep
  `Ctrl` held down.
- The folder lists include Git worktrees outside the searched folder or in hidden folders, and show
  folders with the ticket ID of the workspace first.

## [0.3.2] - 2026-12-28

### Fixed

- A terminal continues with the output it received and warns when `hc attach` sends an incomplete
  or missing initial frame.
- Closing a diff releases its annotation state instead of keeping the closed sidebar and layout in
  memory.

## [0.3.1] - 2026-12-22

### Fixed

- Claude Code's input prompt could split across extra rows after focus or a resize.
- Full-width lines stay aligned when a terminal is hidden during a resize.

## [0.3.0] - 2026-12-16

### Added

- Annotations in the diff: `a` in the changed files for a file, a folder or the entire diff, `ga` for
  lines and `gA` for a whole change. `A` edits all of them, `y` copies them and `S` sends them to an
  agent. Vimuxia asks before it removes annotations that are not copied or sent.

### Fixed

- A closed fold in the diff shows how many unchanged lines it hides. In LazyVim it looked like the
  last line of the file.
- Both sides of the diff stay aligned when the mouse wheel scrolls one without focus, and after
  switching the view.

## [0.2.0] - 2026-12-15

### Added

- `c` in the sidebar sets the folder of a workspace: new terminals start there, and its diff
  uses it.
- Without a picker plugin, the folder list and `:VimuxiaFind` complete names with `Tab` instead of
  showing a numbered list.

### Changed

- The README has tables for the keys of the changed files, and a section about folders.

## [0.1.0] - 2026-12-15

First tagged release.

### Added

- Sidebar with the machines, workspaces, tabs and running agents of Herdr Core.
- Local and remote terminals that keep running after you detach or quit Neovim.
- Clipboard image upload on macOS, and experimental image display in Ghostty and Kitty.
- Changed files of a workspace in the sidebar, with `D` or `:VimuxiaDiff`. It works on local and
  remote machines, and with several repositories or worktrees in one folder.
- Diff preview while moving through the files. `Enter` goes to the diff and `Backspace` returns.
- Side-by-side and inline diff views, switched with `s`. Unchanged text is folded.
- A question with a searchable folder list when the folder has no repository, has too many, or
  mixes tickets. Vimuxia remembers the chosen folder for each workspace.

### Changed

- Only `Ctrl-\` followed by `Ctrl-N` leaves Terminal mode. `Esc` always goes to the program, and
  pressing it twice no longer leaves Terminal mode.

[0.4.1]: https://github.com/gigovich/vimuxia/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/gigovich/vimuxia/compare/v0.3.2...v0.4.0
[0.3.2]: https://github.com/gigovich/vimuxia/compare/v0.3.1...v0.3.2
[0.3.1]: https://github.com/gigovich/vimuxia/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/gigovich/vimuxia/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/gigovich/vimuxia/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/gigovich/vimuxia/releases/tag/v0.1.0
