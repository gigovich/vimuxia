# Vimuxia

Open local and remote [Herdr Core](https://herdr.dev/core/) terminals in Neovim. Browse workspaces, switch between running agents, and scroll back through terminal output without leaving the editor. Detach or quit Neovim and the programs keep running on their machines.

![Vimuxia in Neovim: the sidebar shows two machines, with a shell open in the main window](assets/vimuxia.png)

Vimuxia is an independent plugin. It shares workspaces and tabs with **Herdr App** through `hc`. The desktop app doesn't need to be open. The older Herdr TUI uses a different server.

## Install

- Neovim 0.12+ on a Unix-like system with `/bin/sh`.
- [Herdr Core](https://github.com/herdrdev/herdr-core) with `hc` on your `PATH`. Tested with `hc` 0.1.23.
- A [Nerd Font](https://www.nerdfonts.com/) for the sidebar icons.

With [lazy.nvim](https://github.com/folke/lazy.nvim), add this plugin spec. In LazyVim, save it as `lua/plugins/vimuxia.lua` inside your Neovim config directory.

```lua
return {
  "gigovich/vimuxia",
  cmd = { "Vimuxia", "VimuxiaToggle", "VimuxiaAgents", "VimuxiaFind", "VimuxiaDetach", "VimuxiaDiff" },
  keys = {
    { "<leader>vv", "<cmd>VimuxiaToggle<cr>", desc = "Toggle Herdr sidebar" },
    { "<leader>vf", "<cmd>VimuxiaFind<cr>", desc = "Find a machine, workspace or tab" },
    { "<leader>va", "<cmd>VimuxiaAgents<cr>", desc = "Show Herdr agents" },
    { "<leader>vd", "<cmd>VimuxiaDetach<cr>", desc = "Detach from Herdr terminal" },
    { "<leader>vc", "<cmd>VimuxiaDiff<cr>", desc = "Show changed files" },
  },
  opts = {},
}
```

The mappings above are optional. With another plugin manager, install `gigovich/vimuxia` on the runtime path and use the commands directly. No setup call is required for the defaults.

## First session

1. Run `hc ls` in a shell to check that Core is available. To add an SSH host, run `hc machine add my-server` using a host you can already reach over SSH.
2. Run `:Vimuxia` to open or focus the sidebar. If you have no terminals yet, select **Local**, press `n`, and name your first workspace.
3. Press `Enter` on a tab to use the current content window, or `v` for a vertical split. A tab shows the running program unless you gave it a name.
4. Press `Ctrl-\` followed by `Ctrl-N` to leave Terminal mode, then run `:VimuxiaDetach` to return to your editor without stopping the program.

`:VimuxiaFind` uses `vim.ui.select`. Install a fuzzy picker that implements it, such as [Snacks](https://github.com/folke/snacks.nvim), for filtering as you type. Without one, type part of a name and press `Tab` to see the matches. Selecting a tab opens it directly; selecting a machine or workspace focuses it in the sidebar.

## Controls

| Sidebar | Action |
| --- | --- |
| `Enter` or click | Open a terminal, or fold/unfold a machine or workspace |
| `v` / `h` | Open a vertical split / read a separate history snapshot |
| `/` | Find a machine, workspace or tab |
| `n` | Create a workspace on a machine, or a tab in a workspace |
| `R` | Rename the selected workspace or tab |
| `x` | Close the selected workspace or tab after confirmation |
| `c` | Choose the folder of the workspace, where its new terminals start and `D` looks for changes |
| `D` | Show the changed files of the workspace or tab in the sidebar |
| `a` / `r` | Toggle the agents filter / reconnect to Core |
| `?` / `q` | Show help / close the sidebar |

### Changed files

`D` lists what differs from the default branch on the remote: commits on your branch, uncommitted changes and new files. It scans the folder where the selected terminal is now, on its own machine. Inside a repository, it shows the whole repository. Otherwise, it looks for repositories up to three folders deep. Several repositories or worktrees are shown as groups. Git must be installed on that machine.

Moving to a file, also with a click, shows a read-only preview of its diff and keeps the focus in the sidebar. `Enter` goes to the diff, where local files are editable and remote files are read-only. There, `]c` and `[c` go to the next and previous change, and `Backspace` in Normal mode returns to the file list. On a folder, `Enter` folds it. The diff is side by side. `s`, or `⇄ View` at the top, switches to one window with the old lines shown between the new ones, and back. Unchanged text is folded: `zo` opens one fold, `zR` opens all. `← Workspaces` at the top, `D` or `Backspace` returns to the workspaces, `r` scans again. `f` chooses the folder for this workspace, for example the folder that holds all worktrees of one task. Vimuxia remembers it on this computer. To undo this, press `f` and choose `Forget the saved folder`. Leaving the list or closing the sidebar also closes the diff.

`:VimuxiaDiff` opens the same list for the active terminal, or for the selected line when the sidebar has focus. `:VimuxiaDiff {folder}` uses another folder on the same machine. `:VimuxiaDiff!` also lists repositories inside repositories, such as submodules.

Vimuxia asks for a folder when the current one does not exist, is your home folder or `/`, has more than 10 repositories, has none, takes too long to scan, or mixes changed branches with different ticket IDs such as `ABC-12` and `ABC-15`. It does not check the size or tickets of a saved folder. The question lists the repositories under the current folder of the workspace, or under `{folder}` after `:VimuxiaDiff {folder}`. With 10 or fewer, it also offers the parent folder, but never the one above your home folder. Folders below the searched one are shown without its path. When there are none, `Search the home folder…` lists the ones in the home folder of that machine. Both lists skip the home folders `Library`, `Music`, `Pictures` and `Movies`. It uses `vim.ui.select`, so a picker such as Snacks lets you search the folders by typing. Without one, type part of a name and press `Tab`, or type a path that starts with `/` or `~`.

`c` on a workspace or tab offers the same folder list, always with `Search the home folder…`, and saves the choice in the shared Herdr layout. `n` on the workspace then starts terminals there, while `n` on a tab still uses the folder of that tab. Running terminals do not move.

**Closing is not detaching.** `x` changes the shared Herdr layout and stops the programs in the closed panes unless they are also displayed in another tab. Use `:VimuxiaDetach` to disconnect only this viewer.

Inside a terminal, `Ctrl-6` switches to the previous Vimuxia terminal. `Ctrl-\` followed by `Ctrl-N` returns to Normal mode. `Esc` always goes to the running program. Use `i` to resume typing. If an application captures the mouse wheel, hold `Shift` while scrolling to browse Neovim's scrollback.

## Options

Pass these to `require("vimuxia").setup()` or put them in the `opts` table above.

| Option | Default | Meaning |
| --- | --- | --- |
| `hc` | `"hc"` | Executable name or path to Herdr Core |
| `max_hidden` | `8` | Hidden terminal buffers to keep attached. Use `false` for unlimited. Eviction disconnects the viewer, not the program. |
| `image_cache_mb` | `64` | Disk budget in MiB across all machines. Set to `0` to clear and disable the image cache. |

## Images

On macOS, `Ctrl-V` in Terminal mode uploads a clipboard image (up to 8 MiB) to the **selected terminal's machine** and inserts the file path. Without an image, Vimuxia passes `Ctrl-V` through.

Image display is experimental. Use Ghostty or Kitty with `termguicolors` enabled, outside tmux and Zellij. Vimuxia can restore previously received PNGs when Herdr's history retains their Kitty Unicode placeholders. Core doesn't resend missing image data.

Images may persist locally under `stdpath('cache')/vimuxia/images`, including images from remote machines. Vimuxia evicts least recently used images first, with an additional limit of 512 files. Set `image_cache_mb = 0` if you don't want images stored on disk.

## License

[MIT](LICENSE)
