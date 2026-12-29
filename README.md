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
3. Move to a tab to preview its live terminal without leaving the sidebar. Press `Enter` to focus the terminal and start typing, or `v` to open it in a vertical split.
4. Press `Ctrl-\` followed by `Ctrl-N` to leave Terminal mode, then run `:VimuxiaDetach` to return to your editor without stopping the program.

`:VimuxiaFind` uses `vim.ui.select`. Install a fuzzy picker that implements it, such as [Snacks](https://github.com/folke/snacks.nvim), for filtering as you type. Without one, type part of a name and press `Tab` to see the matches. Selecting a tab opens it directly; selecting a machine or workspace focuses it in the sidebar.

## Controls

| Sidebar | Action |
| --- | --- |
| Move to a tab or type its number | Show the live terminal and keep focus in the sidebar |
| `Enter` or click a tab | Focus the terminal and start typing immediately |
| `Enter` or click on a machine or workspace | Fold or unfold it |
| `v` / `h` | Open a vertical split / read a separate history snapshot |
| `/` | Find a machine, workspace or tab |
| `0`–`9` | Jump to a [numbered machine, workspace or tab](#numbered-navigation) |
| `n` | Create a workspace on a machine, or a tab in a workspace |
| `R` | Rename the selected workspace or tab |
| `x` | Close the selected workspace or tab after confirmation |
| `c` | Choose the folder of the workspace, where its new terminals start and `D` looks for changes |
| `D` | Show the changed files of the workspace or tab in the sidebar |
| `a` / `r` | Toggle the agents filter / reconnect to Core |
| `?` / `q` | Show help / close the sidebar |

### Numbered navigation

Machines, workspaces and tabs share one sequence down the right side of the sidebar, just before the agent status icons. Only visible, selectable rows count. Folding or filtering the list updates the numbers.

Press `1` to move immediately to row 1. Press `2` within one second to jump again to row 12. Wait longer or press `Esc` to start a new number. `Enter` opens the selected tab or toggles the selected machine or workspace. Set `opts = { numbers = false }` to hide the numbers and restore Normal-mode counts.

### Changed files

`D` lists what differs from the default branch on the remote: commits on your branch, uncommitted changes and new files. It works on local and remote machines, and Git must be installed there. Several repositories or worktrees are shown as groups.

| Changed files | Action |
| --- | --- |
| Move to a file, or click it | Preview its diff and keep the focus in the list |
| `Enter` | Go to the diff, or fold a folder |
| `s` | Switch between side by side and one window with the old lines between the new ones |
| `f` | Choose another folder for the diff |
| `r` | Scan again |
| `a` | Annotate the selected file or folder, or the entire diff on the `DIFF` line |
| `A` / `y` / `S` | Open / copy / send all [annotations](#annotations) |
| `p` | Choose a [pull request](#pull-requests), or return to the local changes |
| `D` or `Backspace` | Return to the workspaces |

In the diff, local files are editable and remote files are read-only. `]c` and `[c` go to the next and previous change, and `Backspace` in Normal mode returns to the list. Unchanged text is folded: `zo` opens one fold, `zR` opens all. Leaving the list or closing the sidebar also closes the diff.

`:VimuxiaDiff` opens the same list for the active terminal, or for the selected line when the sidebar has focus. `:VimuxiaDiff {folder}` uses another folder on the same machine. `:VimuxiaDiff!` also lists repositories inside repositories, such as submodules.

### Annotations

Write comments on a diff, then give all of them to an agent. The changed files show how many you have.

| In the diff | Action |
| --- | --- |
| `ga` | Annotate the line, or edit the annotation that covers it. In Visual mode, annotate the selected lines |
| `gA` | Annotate the whole change under the cursor |

`Ctrl-S` saves an annotation and closes its window. `q` in Normal mode closes it and asks about unsaved text. Save an empty text to remove the annotation.

In the changed files, `A` opens all annotations in one window, where you can edit or remove them. `y` copies them to the clipboard. `S` sends them to an agent of the workspace, or of the machine when the workspace has none, and presses Enter, so the agent starts at once. Without a clipboard tool, `y` uses the unnamed register. They have this format:

```
# /home/me/project
Comment for the entire diff

# /home/me/project/src/a.lua
Comment for a file or folder

# /home/me/project/src/a.lua[12-15]
Comment for lines

# /home/me/project/src/a.lua[old 8]
Comment for a deleted line
```

Returning to the workspaces, choosing another folder or pull request, or closing the sidebar with `q` removes the annotations. If some are not copied or sent yet, Vimuxia asks first. `:q` cannot ask, so it keeps them until you open the same diff again. Annotations are not saved to disk, so they are lost when Neovim closes.

Line numbers do not follow later edits of the file. The inline view has no mark for annotations on deleted lines. While a diff is open, `ga` hides the built-in character info and the LazyVim keys `gai` and `gao`.

### Pull requests

Press `p` in the changed files to review a GitHub pull request. The list has the pull requests of the branches in the shown repositories and worktrees, and the ones in these repositories that wait for your review. It needs the [GitHub CLI](https://cli.github.com/) on the machine of the workspace, logged in with `gh auth login`. In a clone of a fork, add the original repository as the `upstream` remote, or run `gh repo set-default {owner}/{repo}` with it.

The diff then shows the code of the pull request, not your files, and both sides are read-only. Vimuxia fetches missing commits, but does not check out or change any branch. A warning appears when the worktree of the branch is at another commit.

| Key | Action |
| --- | --- |
| `C` in the changed files | Read all open review comments |
| `K` in the diff | Read the review comments on the line |
| `P` in the changed files | Publish your annotations as one review: comment, approve or request changes |
| `p` | Choose another pull request, or `Local changes` |

`P` always asks before it publishes. Annotations on lines become review comments. Notes on files, folders and the entire diff go to the text of the review, and so do lines that are too far from a change for GitHub. On your own pull request you can comment, but not approve or request changes.

`y` and `S` also include the open review comments, so an agent can fix them. Other people wrote these comments: read them before you send them to an agent. Resolved comments and the general conversation of the pull request are not shown.

### Folders

`D` on a workspace line uses the folder you saved for the workspace, or else the folder of the workspace. If the workspace has no folder, it uses the folder of its first terminal. `D` on a tab line always uses the folder where its terminal is now. `:VimuxiaDiff` outside the sidebar uses the saved folder of the workspace, or else the folder of the active terminal. Inside a repository, it shows the whole repository. Otherwise, it looks for repositories up to three folders deep.

| Key | What the chosen folder changes |
| --- | --- |
| `f` in the changed files | Only the diff of the workspace, for example to see all worktrees of one task. Vimuxia remembers it on this computer. To undo this, press `f` and choose `Forget the saved folder`. The diff of a tab line does not remember it. |
| `c` in the sidebar | The workspace itself, in the shared Herdr layout, and its diff. `n` on the workspace then starts terminals there, while `n` on a tab still uses the folder of that tab. Running terminals do not move. |

Both keys list the repositories under the current folder of the workspace, under the folder of the terminal on a tab line, or under `{folder}` after `:VimuxiaDiff {folder}`. With 10 or fewer, the parent folder is also offered, but never the one above your home folder. `Search the home folder…` lists the repositories in the home folder of that machine. `c` always offers it, and `f` only when there are no repositories. The lists include all Git worktrees of the found repositories, also the ones in hidden folders like `~/.codex/worktrees`, and start with folders that have the ticket ID of the workspace. The search skips `Library`, `Music`, `Pictures` and `Movies` in the home folder.

With a picker such as Snacks, type to search the list. Without one, type part of a name and press `Tab`, or type a path that starts with `/` or `~`.

Vimuxia asks for a folder by itself when the current one does not exist, is your home folder or `/`, has more than 10 repositories, has none, takes too long to scan, or mixes changed branches with different ticket IDs such as `ABC-12` and `ABC-15`. It does not check the size or tickets of a saved folder.

### Terminals

**Closing is not detaching.** `x` changes the shared Herdr layout and stops the programs in the closed panes unless they are also displayed in another tab. Use `:VimuxiaDetach` to disconnect only this viewer.

Inside a terminal, `Ctrl-6` switches to the previous Vimuxia terminal. `Ctrl-\` followed by `Ctrl-N` returns to Normal mode. `Esc` always goes to the running program. Use `i` to resume typing. If an application captures the mouse wheel, hold `Shift` while scrolling to browse Neovim's scrollback.

Press `Ctrl-\` then `m` to open the sidebar at the active tab in either mode. You can pause between keys or keep `Ctrl` held for `m`. Neovim treats `Ctrl-M` and `Enter` alike after this prefix.

## Options

Pass these to `require("vimuxia").setup()` or put them in the `opts` table above.

| Option | Default | Meaning |
| --- | --- | --- |
| `hc` | `"hc"` | Executable name or path to Herdr Core |
| `numbers` | `true` | Show numbers and enable digit navigation in the sidebar |
| `number_timeout_ms` | `1000` | Time in milliseconds to type the next digit of a jump number |
| `max_hidden` | `8` | Hidden terminal buffers to keep attached. Use `false` for unlimited. Eviction disconnects the viewer, not the program. |
| `image_cache_mb` | `64` | Disk budget in MiB across all machines. Set to `0` to clear and disable the image cache. |

## Images

On macOS, `Ctrl-V` in Terminal mode uploads a clipboard image (up to 8 MiB) to the **selected terminal's machine** and inserts the file path. Without an image, Vimuxia passes `Ctrl-V` through.

Image display is experimental. Use Ghostty or Kitty with `termguicolors` enabled, outside tmux and Zellij. Vimuxia can restore previously received PNGs when Herdr's history retains their Kitty Unicode placeholders. Core doesn't resend missing image data.

Images may persist locally under `stdpath('cache')/vimuxia/images`, including images from remote machines. Vimuxia evicts least recently used images first, with an additional limit of 512 files. Set `image_cache_mb = 0` if you don't want images stored on disk.

## License

[MIT](LICENSE)
