local api = vim.api
local annotations = require('vimuxia.annotations')
local core = require('vimuxia.herdr')
local inline = require('vimuxia.inline')
local pr = require('vimuxia.pr')
local spaces = require('vimuxia.spaces')
local terminal = require('vimuxia.terminal')
local ns = api.nvim_create_namespace('vimuxia.diff')
local max_repos = 10
local width = 40
local side_by_side = true
local window_options = { 'winbar', 'foldenable', 'foldexpr', 'foldlevel', 'foldmethod', 'foldtext' }
-- LazyVim's empty 'foldtext' makes a closed fold look like the last line of the file.
local foldtext = [[printf('⋯ unchanged lines: %d  [zo]', v:foldend - v:foldstart + 1)]]
local status_hl = { A = 'Added', ['?'] = 'Added', D = 'Removed' }
local scan_errors = { [3] = 'Folder not found', [4] = 'Git is not installed', [5] = 'No Git repository here' }
local M = {}

-- Output is NUL-separated: the root, then per repository "wide", "list" or "bad" and its path,
-- or "repo" path branch base-name base, its files as
-- status/path pairs or "? path", and "end". A limit of 0 accepts any folder,
-- and -1 only lists the repositories, with all their worktrees.
-- A third argument also lists repositories inside repositories.
local scan = [==[
case $1 in '~' | '~/'*) set -- "$HOME${1#?}" "$2" "$3" "$4" ;; esac
cd -- "$1" 2>/dev/null || exit 3
command -v git >/dev/null || exit 4
export GIT_OPTIONAL_LOCKS=0
top=$(git rev-parse --show-toplevel 2>/dev/null)
[ -n "$top" ] && [ -n "$(git ls-files -- . | head -n 1)" ] && cd "$top"
root=$(pwd -P)
home=$(cd && pwd -P)
if [ -e .git ] && [ -z "$3" ]; then repos=$root
else
  # Testing each folder for .git starts a process per folder, so filter nested repositories here.
  # macOS guards ~/Library and media folders, and searching them is slow.
  repos=$(find "$root" -mindepth 1 -maxdepth "$4" \( -path "$home/Library" -o -path "$home/Music" \
    -o -path "$home/Pictures" -o -path "$home/Movies" -o -name node_modules -o -name '.?*' ! -name .git \) -prune \
    -o -name .git -print -prune 2>/dev/null | sed 's,/\.git$,,' |
    awk -v all="$3" '{ r[$0] } END { for (p in r) { q = p; while (!all && sub("/[^/]*$", "", q)) if (q in r) nested = 1
      if (!nested) print p; nested = 0 } }')
  [ -n "$repos" ] || repos=$top
fi
[ -n "$repos" ] || exit 5
n=$(printf '%s\n' "$repos" | wc -l)
printf '%s\0' "$root"
wide=
if [ "$2" -ne 0 ]; then
  [ "$n" -gt "$2" ] && wide=wide
  [ "$2" -lt 0 ] && wide=list
  for r in "$root" "$repos"; do case $r in / | "$home") wide=wide ;; esac; done
fi
# Worktrees can be outside the folder, or in a hidden one.
[ "$2" -ge 0 ] || repos=$(printf '%s\n' "$repos" | while IFS= read -r r; do
  printf '%s\n' "$r"
  [ -f "$r/.git" ] || [ -d "$r/.git/worktrees" ] || continue
  git -C "$r" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p' |
    while IFS= read -r w; do [ ! -e "$w/.git" ] || printf '%s\n' "$w"; done
done | sort -u)
printf '%s\n' "$repos" | sort | while IFS= read -r r; do
  [ -z "$wide" ] || { printf '%s\0%s\0' "$wide" "$r"; continue; }
  cd "$r" 2>/dev/null && git rev-parse --git-dir >/dev/null 2>&1 || { printf 'bad\0%s\0' "$r"; continue; }
  name= base=
  for b in origin/HEAD origin/main origin/master origin/develop main master; do
    git rev-parse -q --verify "$b^{commit}" >/dev/null && { name=$b; break; }
  done
  [ "$name" = origin/HEAD ] && name=$(git rev-parse --abbrev-ref origin/HEAD)
  [ -n "$name" ] && base=$(git merge-base HEAD "$name" 2>/dev/null)
  [ -n "$base" ] || { name=HEAD; base=$(git rev-parse -q --verify HEAD); }
  [ -n "$base" ] || { name='empty tree'; base=$(git hash-object -t tree /dev/null); }
  printf 'repo\0%s\0%s\0%s\0%s\0' "$r" "$(git branch --show-current)" "$name" "$base"
  git diff --name-status --no-renames -z "$base" -- &&
    git ls-files --others --exclude-standard -t -z || exit 6
  printf 'end\0'
done
]==]

-- Output is the base size, the base text, the current kind, then the current text.
-- With a fourth argument, the current text comes from this commit and not from the disk.
local pair = [==[
cd -- "$1" || exit 3
base() { git cat-file blob "$2:$3" 2>/dev/null; }
printf '%d\n' "$(base "$@" | wc -c)"
base "$@"
if [ -n "$4" ]; then
  case $(git ls-tree "$4" -- "$3") in
    '') echo none ;;
    160000* | 040000*) echo dir ;;
    *) echo file; git cat-file blob "$4:$3" ;;
  esac
elif [ -L "$3" ]; then echo link; readlink -n "$3"
elif [ -f "$3" ]; then echo file; cat -- "$3"
elif [ -d "$3" ]; then echo dir
else echo none; fi
]==]

local function insert(node, path, file)
  for part in vim.gsplit(path, '/', { plain = true, trimempty = true }) do
    node.children[part] = node.children[part] or { children = {} }
    node = node.children[part]
  end
  node.file = file
end

local resolve = [==[
case $1 in '~' | '~/'*) set -- "$HOME${1#?}" ;; esac
cd -- "$1" && pwd -P
]==]

local function parse_scan(out)
  local fields, i = vim.split(out, '\0', { plain = true }), 0
  local function take()
    i = i + 1
    return fields[i]
  end
  local result = { root = take(), repos = {} }
  while true do
    local kind = take()
    if not kind or kind == '' then return result end
    result.wide = kind == 'wide'
    local repo = { path = take(), children = {}, bad = kind == 'bad' }
    result.repos[#result.repos + 1] = repo
    if kind == 'repo' then
      repo.branch, repo.base_name, repo.base = take(), take(), take()
      for status in take do
        if status == 'end' then break end
        local path
        if vim.startswith(status, '? ') then
          status, path = '?', status:sub(3)
        else
          path = take()
        end
        insert(repo, path, { key = repo.path .. '/' .. path, repo = repo, path = path, status = status })
      end
    end
  end
end

local function parse_pair(out)
  local size, rest = out:match('^(%d+)\n(.*)$')
  local kind, current = rest:sub(size + 1):match('^(%l+)\n(.*)$')
  return rest:sub(1, size), kind, current
end

local function to_lines(text)
  text = text:gsub('^\239\187\191', ''):gsub('\n$', '')
  local lines = vim.split(text, '\n', { plain = true })
  for i, line in ipairs(lines) do lines[i] = line:gsub('\r$', '') end
  return lines
end

local function scratch(text, path)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, to_lines(text))
  vim.bo[buf].bufhidden, vim.bo[buf].modifiable = 'wipe', false
  vim.bo[buf].filetype = vim.filetype.match({ buf = buf, filename = path }) or ''
  return buf
end

local function close_diff(tree)
  local diff = tree.diff
  tree.diff = nil
  if not diff then return end
  local win, previous = diff.win, diff.previous
  if diff.clear then diff.clear() end
  if diff.unmap then diff.unmap() end
  for buf in pairs(diff.sides) do annotations.clear(buf) end
  -- Closing fails when the user has left only this window open.
  pcall(api.nvim_win_close, diff.base_win, true)
  if diff.sizes and #api.nvim_tabpage_list_wins(0) == diff.windows then vim.cmd(diff.sizes) end
  if api.nvim_win_is_valid(win) then
    if diff.base_win then api.nvim_win_call(win, vim.cmd.diffoff) end
    -- Leave the window alone if the user has opened something else in it.
    if api.nvim_win_get_buf(win) == diff.buf then
      for name, value in pairs(diff.options) do vim.wo[win][0][name] = value end
      if diff.created then
        pcall(api.nvim_win_close, win, true)
      else
        -- :hide keeps unsaved edits without 'hidden'.
        local restore = api.nvim_buf_is_valid(previous) and 'keepalt hide buffer ' .. previous or 'hide enew'
        api.nvim_win_call(win, function() vim.cmd(restore) end)
      end
    end
  end
  if not api.nvim_buf_is_valid(previous) then return end
  vim.bo[previous].bufhidden = diff.bufhidden
  if diff.bufhidden == 'wipe' and not vim.fn.win_findbuf(previous)[1] then
    api.nvim_buf_delete(previous, { force = true })
  end
end

local function mark(tree)
  local diff = tree.diff
  if not diff or not tree.notes then return end
  for buf, old in pairs(diff.sides) do
    if api.nvim_buf_is_valid(buf) then annotations.mark(tree.notes, buf, diff.file.key, old) end
  end
end

local function annotate_lines(tree, whole)
  local diff, buf = tree.diff, api.nvim_get_current_buf()
  if not diff or not tree.notes then return end
  local path, old = diff.file.key, diff.sides[buf]
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  -- The side of a new or deleted file that has no text.
  if #lines == 1 and lines[1] == '' then return annotations.edit(tree.notes, annotations.target(path)) end
  local first, last = vim.fn.line('.'), vim.fn.line('v')
  if whole then
    local current = diff.sides[diff.buf] and { '' } or api.nvim_buf_get_lines(diff.buf, 0, -1, false)
    first, last, old = inline.change_at(diff.base, current, first, old)
    if not first then return vim.notify('Vimuxia: no change under the cursor', vim.log.levels.INFO) end
  elseif vim.fn.mode() == 'n' then
    return annotations.edit_line(tree.notes, path, first, old)
  else
    if first > last then first, last = last, first end
    vim.cmd('normal! \27')
  end
  annotations.edit(tree.notes, annotations.target(path, first, last, old))
end

-- Nvim binds scrolling and the cursor only after a Normal mode command in the window.
local function sync(win)
  api.nvim_win_call(win, function() vim.cmd.normal({ vim.keycode('<Ignore>'), bang = true }) end)
end

-- A preview is plain text, so browsing does not load files or start language servers.
local function open_diff(view, tree, file, base, kind, current, editable)
  local last = tree.diff and tree.diff.win
  close_diff(tree)
  local is_local = editable and tree.machine == '' and kind == 'file' and not tree.pr
  local deleted = kind == 'none' and not side_by_side
  local buf = is_local and vim.fn.bufadd(file.repo.path .. '/' .. file.path)
    or scratch(deleted and base or current, file.path)
  local content = last and api.nvim_win_is_valid(last) and last or terminal.content_window(view.win)
  local win = content or api.nvim_open_win(scratch('', ''), false, { split = 'right', win = view.win })
  local previous = api.nvim_win_get_buf(win)
  local diff = {
    win = win, buf = buf, created = not content, previous = previous, options = {},
    file = file, editable = editable, sides = { [buf] = deleted },
  }
  tree.diff = diff
  diff.reopen = function()
    local keep = editable and api.nvim_win_is_valid(win) and api.nvim_win_call(win, vim.fn.winsaveview)
    open_diff(view, tree, file, base, kind, current, editable)
    mark(tree)
    if not keep or not tree.diff then return end
    api.nvim_win_call(tree.diff.win, function() vim.fn.winrestview(keep) end)
    if tree.diff.base_win then sync(tree.diff.win) end
  end
  -- A history buffer would be wiped here and could not come back.
  diff.bufhidden = vim.bo[previous].bufhidden
  vim.bo[previous].bufhidden = 'hide'
  -- Load the file in its window, so that filetype plugins can set window options.
  local ok, err = pcall(api.nvim_win_call, win, function() vim.cmd('keepalt buffer ' .. buf) end)
  if not ok then
    close_diff(tree)
    return vim.notify('Vimuxia: ' .. err, vim.log.levels.ERROR)
  end
  local old = base
  if is_local then
    vim.bo[buf].buflisted = true
    -- An agent may have changed a file that is already loaded.
    vim.cmd.checktime(buf)
    local encoding = vim.bo[buf].fileencoding
    if encoding ~= '' and encoding ~= 'utf-8' then old = vim.iconv(base, encoding, 'utf-8') or base end
  end
  diff.base = to_lines(old)
  local keys = {
    ['<BS>'] = { 'Back to changed files', function() api.nvim_set_current_win(view.win) end },
    ga = { 'Annotate line or selection', function() annotate_lines(tree) end, { 'n', 'x' } },
    gA = { 'Annotate change', function() annotate_lines(tree, true) end },
  }
  if tree.pr then
    keys.K = { 'Read the review comments on the line', function()
      pr.show_line(tree.pr_data.comments, file.key, diff.sides[api.nvim_get_current_buf()])
    end }
  end
  diff.unmap = inline.map(buf, keys)
  for _, name in ipairs(window_options) do diff.options[name] = vim.wo[win][name] end
  vim.wo[win][0].foldtext = foldtext
  local path = file.path:gsub('%c', ' '):gsub('%%', '%%%%')
  local base_name = file.repo.base_name:gsub('%%', '%%%%')
  if not side_by_side then
    vim.wo[win][0].winbar = ' ' .. path .. '  vs ' .. base_name
    if deleted then return inline.show_deleted(buf) end
    diff.clear = inline.show(win, buf, diff.base)
    return
  end
  -- 'equalalways' resizes other splits when the base window opens and closes.
  diff.sizes, diff.windows = vim.fn.winrestcmd(), #api.nvim_tabpage_list_wins(0)
  diff.base_win = api.nvim_open_win(scratch(old, file.path), false, { split = 'left', win = win })
  local base_buf = api.nvim_win_get_buf(diff.base_win)
  diff.sides[base_buf] = true
  inline.map(base_buf, keys)
  vim.wo[diff.base_win][0].foldtext = foldtext
  vim.wo[diff.base_win][0].winbar = ' ' .. base_name .. ': ' .. path
  vim.wo[win][0].winbar = ' ' .. path
  for _, side in ipairs({ diff.base_win, win }) do api.nvim_win_call(side, vim.cmd.diffthis) end
  -- The mouse wheel scrolls only the window under it when another one has focus.
  api.nvim_create_autocmd('WinScrolled', {
    callback = function()
      if tree.diff ~= diff then return true end
      local event, focused = vim.v.event, api.nvim_get_current_win()
      local base_moved, moved = event[tostring(diff.base_win)], event[tostring(win)]
      if base_moved and moved then return end
      local side = base_moved and diff.base_win or moved and win
      if not side or side == focused then return end
      -- Scrolling one side must not move the cursor where the user is typing.
      vim.wo[side][0].cursorbind = false
      sync(side)
      vim.wo[side][0].cursorbind = true
    end,
  })
end

local function draw(tree)
  if not api.nvim_win_is_valid(tree.win) then return end
  local scanned = tree.scanned
  local lines, rows, marks = {}, {}, {}
  local current = tree.rows[api.nvim_win_get_cursor(tree.win)[1]]
  local selected, first, changed
  local total, counts = annotations.counts(tree.notes)
  local _, comment_counts = annotations.counts(tree.pr_data and tree.pr_data.comments)
  local function add(line, row, hl, start, length)
    local count = row and row.path and counts[annotations.target(row.path)]
    if count then line = line .. '  ✎' .. count end
    count = row and row.file and comment_counts[annotations.target(row.path)]
    if count then line = line .. '  ●' .. count end
    lines[#lines + 1] = line:gsub('%c', ' ')
    if hl then marks[#marks + 1] = { #lines - 1, start or 0, (start or 0) + (length or #line), hl } end
    if not row then return end
    rows[#lines] = row
    if row.file then first = first or #lines end
    if current and current.key and current.key == row.key then selected = #lines end
  end
  local function fold(label, key, depth)
    local arrow = tree.collapsed[key] and '▸ ' or '▾ '
    add((' '):rep(depth * 2 + 1) .. arrow .. label, { key = key, path = key:sub(1, -2) }, 'Directory')
    return not tree.collapsed[key]
  end
  local function walk(node, path, depth)
    local folders, files = {}, {}
    for name, child in pairs(node.children) do
      if next(child.children) then folders[#folders + 1] = name end
      if child.file then files[#files + 1] = name end
    end
    table.sort(folders)
    table.sort(files)
    for _, name in ipairs(folders) do
      local child, label = node.children[name], name
      while true do
        local only = next(child.children)
        if next(child.children, only) or child.children[only].file then break end
        child, label = child.children[only], label .. '/' .. only
      end
      local key = path .. label .. '/'
      if fold(label, key, depth) then walk(child, key, depth + 1) end
    end
    for _, name in ipairs(files) do
      local file = node.children[name].file
      local indent = depth * 2 + 1
      add((' '):rep(indent) .. file.status .. ' ' .. name, { key = file.key, path = file.key, file = file },
        status_hl[file.status] or 'Changed', indent, 1)
    end
  end

  local machine = tree.machine == '' and 'Local' or tree.machine
  local loading = (tree.jobs.scan or tree.listing) and ' Loading…' or ''
  local repos = scanned and scanned.repos or {}
  local single = #repos == 1 and repos[1].base and repos[1]
  local folder = single and single.path or scanned and scanned.root or tree.folder
  add(' ← Workspaces', { action = tree.back }, 'Special')
  local mode = side_by_side and 'side by side' or 'inline'
  add(' ⇄ View: ' .. mode .. '  [s]', { key = 'view', action = tree.switch }, 'Special')
  add((' ✎ Annotations: %d  [A]'):format(total), { key = 'annotations', action = tree.annotations }, 'Special')
  local title = 'DIFF ' .. vim.fs.basename(folder)
  if tree.pr then
    local open = tree.pr_data and tree.pr_data.open or 0
    add((' ● Open comments: %d  [C]'):format(open), { key = 'comments', action = tree.comments }, 'Special')
    title = ('PR #%d %s'):format(tree.pr.number, tree.pr.title)
  end
  add(' ' .. title, scanned and { key = 'diff', path = folder }, 'Title')
  if tree.error then
    add(' ' .. machine .. loading, nil, 'Comment')
    add(' ' .. tree.error, nil, 'DiagnosticError')
  elseif not scanned then
    add(' ' .. machine .. loading, nil, 'Comment')
  else
    local scope = single and ', vs ' .. single.base_name or (', %d repos'):format(#repos)
    if tree.pr then
      local author = tree.pr_data.author and tree.pr_data.author.login or 'ghost'
      scope = scope .. ', ' .. pr.state(tree.pr_data) .. ', by ' .. author
    elseif tree.saved then
      scope = scope .. ', saved'
    end
    add(' ' .. machine .. scope .. loading, nil, 'Comment')
    add(tree.reason and ' ' .. tree.reason or '', nil, 'DiagnosticWarn')
    for _, repo in ipairs(repos) do
      local key = repo.path .. '/'
      local name = repo.path:sub(#scanned.root + 2)
      if name == '' then name = vim.fs.basename(repo.path) end
      changed = changed or repo.bad or next(repo.children)
      if repo.bad then
        add(' ' .. name .. ': broken repo', { key = key }, 'DiagnosticError')
      elseif next(repo.children) then
        if single then
          walk(repo, key, 0)
        elseif fold(name .. '  vs ' .. repo.base_name, key, 0) then
          walk(repo, key, 1)
        end
      end
    end
    if not changed and not scanned.wide then add(' No changes', nil, 'Comment') end
  end
  if not tree.pr and (tree.error or tree.reason) then add(' Press f to choose a folder', nil, 'Comment') end
  tree.rows = rows
  vim.bo[tree.buf].modifiable = true
  api.nvim_buf_set_lines(tree.buf, 0, -1, false, lines)
  vim.bo[tree.buf].modifiable = false
  api.nvim_buf_clear_namespace(tree.buf, ns, 0, -1)
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(tree.buf, ns, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
  api.nvim_win_set_cursor(tree.win, { selected or first or 1, 0 })
end

local function cancel(tree)
  for _, job in pairs(tree.jobs) do job:kill('sigterm') end
end

-- A newer request of the same kind, or leaving the tree, makes a reply stale.
local function run(view, tree, kind, argv, callback)
  if tree.jobs[kind] then tree.jobs[kind]:kill('sigterm') end
  local job
  job = core.exec(tree.machine, argv, function(result, err)
    if view.tree ~= tree or tree.jobs[kind] ~= job then return end
    tree.jobs[kind] = nil
    callback(result, err)
  end)
  tree.jobs[kind] = job
end

local function saved_folders()
  local path = vim.fn.stdpath('state') .. '/vimuxia/diff-folders.json'
  if not vim.uv.fs_stat(path) then return {}, path end
  local ok, folders = pcall(function() return vim.json.decode(table.concat(vim.fn.readfile(path))) end)
  if ok and type(folders) == 'table' then return folders, path end
  return {}, path, true
end

local function save_folder(key, folder)
  local ok, err = pcall(function()
    local folders, path, broken = saved_folders()
    folders[key] = folder
    vim.fn.mkdir(vim.fs.dirname(path), 'p')
    if broken then assert(vim.uv.fs_rename(path, path .. '.bad')) end
    -- Rename, so that another Nvim never reads a partial file.
    local temp = path .. '.' .. vim.uv.os_getpid()
    vim.fn.writefile({ vim.json.encode(folders) }, temp)
    assert(vim.uv.fs_rename(temp, path))
  end)
  if not ok then vim.notify('Vimuxia: cannot save the diff folder: ' .. err, vim.log.levels.ERROR) end
  return ok
end

local function ticket_of(text)
  local ticket = text:match('%f[%w]%a[%a%d]*%-%d+%f[^%w]')
  return ticket and ticket:upper()
end

local function scope_problem(scanned)
  if scanned.wide then return 'Folder is too wide' end
  local seen, tickets = {}, {}
  for _, repo in ipairs(scanned.repos) do
    local ticket = next(repo.children) and ticket_of(repo.branch)
    if ticket and not seen[ticket] then
      seen[ticket] = true
      tickets[#tickets + 1] = ticket
    end
  end
  if #tickets > 1 then return 'Mixed tickets: ' .. table.concat(tickets, ', ') end
end

-- Every found repository, the folders that lead to it, and one level above a narrow scope.
-- Folders with the ticket ID of the workspace come first.
local function candidates(scanned, ticket)
  local seen, inside = { [scanned.root] = true }, {}
  for _, repo in ipairs(scanned.repos) do
    local path = repo.path
    if path ~= scanned.root and not vim.startswith(path, scanned.root:gsub('/$', '') .. '/') then
      seen[path], seen[vim.fs.dirname(path)] = true, true
    else
      inside[#inside + 1] = path
    end
    while not seen[path] do
      seen[path] = true
      if #path > #scanned.root then path = vim.fs.dirname(path) end
    end
  end
  if not scanned.wide and #inside <= max_repos then
    seen[vim.fs.dirname(#inside == 1 and inside[1] or scanned.root)] = true
  end
  local folders = vim.tbl_keys(seen)
  local pattern = ticket and '%f[%w]' .. vim.pesc(ticket) .. '%f[^%w]'
  local function rank(folder) return pattern and folder:upper():find(pattern) and 0 or 1 end
  table.sort(folders, function(a, b)
    if rank(a) ~= rank(b) then return rank(a) < rank(b) end
    return a < b
  end)
  return folders
end

local function open_file(view, tree, file, focus)
  local diff = tree.diff
  if focus and diff and diff.file == file and diff.editable and api.nvim_win_is_valid(diff.win)
    and api.nvim_win_get_buf(diff.win) == diff.buf then
    return api.nvim_set_current_win(diff.win)
  end
  tree.shown, tree.opened = file.key, focus
  local argv = { 'sh', '-c', pair, 'sh', file.repo.path, file.repo.base, file.path, file.repo.head or '' }
  run(view, tree, 'pair', argv, function(result, err)
    if api.nvim_get_current_win() ~= view.win then
      tree.shown = nil
      return
    end
    if result and result.code ~= 0 then err = vim.trim(result.stderr) end
    if err then
      if not focus then close_diff(tree) end
      return vim.notify('Vimuxia: ' .. err, vim.log.levels.ERROR)
    end
    local base, kind, current = parse_pair(result.stdout)
    -- The path of a deleted file can now lead through a symlink to another file.
    if file.status == 'D' then kind, current = 'none', '' end
    local text = kind ~= 'dir' and not (base .. current):find('\0', 1, true)
    if text then
      open_diff(view, tree, file, base, kind, current, focus)
      mark(tree)
      if focus and tree.diff then api.nvim_set_current_win(tree.diff.win) end
    elseif not focus then
      close_diff(tree)
    elseif kind == 'dir' then
      vim.notify('Vimuxia: no text diff for a submodule or folder', vim.log.levels.INFO)
    else
      vim.notify('Vimuxia: no text diff for a binary file', vim.log.levels.INFO)
    end
  end)
end

-- Wait for the cursor to rest, so that scrolling does not start a request per line.
local function preview(view, tree)
  local function selected()
    if view.tree ~= tree or api.nvim_get_current_win() ~= view.win then return end
    local row = tree.rows[api.nvim_win_get_cursor(view.win)[1]]
    return row and row.file
  end
  local file = selected()
  if not file then return false end
  vim.defer_fn(function()
    if selected() == file and tree.shown ~= file.key then open_file(view, tree, file, false) end
  end, 80)
  return true
end

local load

-- Forgets the shown diff. Returns false when the user wants to stay.
local function reset(tree)
  if not annotations.leave(tree.notes) then return false end
  cancel(tree)
  tree.jobs, tree.listing = {}, nil
  close_diff(tree)
  tree.notes, tree.opened = nil, nil
  return true
end

local function scan_command(folder, limit, nested, depth)
  return { 'sh', '-c', scan, 'sh', folder, tostring(limit), nested and '1' or '', tostring(depth) }
end

-- Asks for one of the found folders, after the given items.
local function pick(machine, found, items, opts)
  local function add(label, action) items[#items + 1] = { label = label, action = action } end
  add('Type a path…', function()
    local completion = machine == '' and 'dir' or nil
    vim.ui.input({ prompt = 'Folder: ', default = opts.default, completion = completion }, function(input)
      if input and vim.trim(input) ~= '' then opts.use(vim.trim(input)) end
    end)
  end)
  if opts.home then add('Search the home folder…', opts.home) end
  for _, folder in ipairs(found.root and candidates(found, opts.ticket) or {}) do
    local label = machine == '' and vim.fn.fnamemodify(folder, ':~') or folder
    if vim.startswith(folder, found.root .. '/') then label = folder:sub(#found.root + 2) end
    add(label, function() opts.use(folder) end)
  end
  require('vimuxia.select').select(items, {
    prompt = opts.prompt,
    path = opts.use,
    format_item = function(item) return item.label end,
    -- Without the result index that Snacks adds, which would match numbers in folder names.
    snacks = { format = 'text', transform = function(item) item.text = item.item.label end },
  }, function(item)
    if item then item.action() end
  end)
end

local choose_folder

-- Lists repositories without comparing them, and deeper than for a diff.
local function search(view, tree, from)
  run(view, tree, 'scan', scan_command(from, -1, true, 6), function(result, err)
    draw(tree)
    if err then vim.notify('Vimuxia: ' .. err, vim.log.levels.ERROR) end
    if api.nvim_get_current_win() ~= view.win then return end
    local known = err and tree.folder == tree.cwd and tree.scanned
    choose_folder(view, tree, result and result.code == 0 and parse_scan(result.stdout) or known or { repos = {} })
  end)
  tree.search = tree.jobs.scan
  draw(tree)
end

choose_folder = function(view, tree, found)
  if not found and tree.search and tree.jobs.scan == tree.search then return end
  -- The error and the scan belong to the shown folder, which can be a saved one.
  local same = tree.folder == tree.cwd
  local failed = same and tree.error and tree.error ~= scan_errors[3] and tree.error ~= scan_errors[5]
  if not found and not failed and not tree.jobs.scan and tree.cwd ~= '/' then return search(view, tree, tree.cwd) end
  found = found or same and tree.scanned or { repos = {} }
  local function use(folder, save)
    if view.tree ~= tree then return end
    if folder ~= tree.folder and not (tree.scanned and folder == tree.scanned.root) then
      if not reset(tree) then return end
    end
    tree.folder, tree.any = folder, true
    load(view, tree, save)
  end
  local items = {}
  local function add(label, action) items[#items + 1] = { label = label, action = action } end
  if tree.reason then add('Show this diff once anyway', function() use(tree.folder) end) end
  if tree.saved then
    add('Forget the saved folder', function()
      if view.tree ~= tree then return end
      if not require('vimuxia.sidebar').focus(view, view.agents) then return end
      save_folder(tree.key, nil)
      M.open(view, tree.row, { nested = tree.nested })
    end)
  end
  local problem = tree.error or tree.reason
  pick(tree.machine, found, items, {
    prompt = (problem and problem .. '. ' or '')
      .. (tree.key and 'Folder for the diff of this workspace:' or 'Folder for this diff:'),
    default = tree.folder,
    ticket = ticket_of(tree.row.space and tree.row.space.name or '') or ticket_of(tree.cwd),
    home = not found.root and function() search(view, tree, '~') end,
    use = function(folder) use(folder, true) end,
  })
end

local function use_notes(view, tree, key)
  tree.notes = annotations.get(tree.machine, key)
  tree.notes.on_change = function()
    if view.tree ~= tree then return end
    draw(tree)
    mark(tree)
  end
end

local function show_first(view, tree)
  if tree.opened then return end
  tree.shown = nil
  if not preview(view, tree) and api.nvim_get_current_win() == view.win then close_diff(tree) end
end

local function load_pr(view, tree)
  pr.load(tree.run, tree.pr, function(data, out, err)
    tree.error, tree.reason = err, nil
    if not err then
      tree.pr_data, tree.scanned = data, parse_scan(out)
      local repo = tree.scanned.repos[1]
      repo.head = data.headRefOid
      if tree.pr.own and repo.branch ~= repo.head then tree.reason = 'The worktree is not at the PR commit' end
      use_notes(view, tree, tree.pr.path .. '#' .. tree.pr.url)
      local notes = tree.notes
      local version = repo.base .. repo.head
      if notes.version and notes.version ~= version then
        -- A file that is still loading would show the old version.
        if tree.jobs.pair then tree.jobs.pair:kill('sigterm') end
        tree.jobs.pair = nil
        close_diff(tree)
        tree.opened = nil
        vim.notify('Vimuxia: the pull request changed; check the lines of your annotations', vim.log.levels.WARN)
      end
      notes.version = version
      notes.comments = data.comments
    end
    draw(tree)
    show_first(view, tree)
    mark(tree)
  end)
  draw(tree)
end

local function choose_pr(view, tree)
  if tree.listing then return end
  local repos = vim.tbl_filter(function(repo) return repo.base end, tree.repos or {})
  if #repos == 0 then return vim.notify('Vimuxia: no repositories to search for pull requests', vim.log.levels.INFO) end
  tree.listing = true
  pr.list(tree.run, repos, function(items, errors)
    tree.listing = nil
    draw(tree)
    if #errors > 0 then vim.notify('Vimuxia: ' .. table.concat(errors, '\n'), vim.log.levels.WARN) end
    if api.nvim_get_current_win() ~= view.win then return end
    if tree.pr then table.insert(items, 1, { label = 'Local changes' }) end
    if #items == 0 then
      if #errors == 0 then vim.notify('Vimuxia: no pull requests for these branches', vim.log.levels.INFO) end
      return
    end
    require('vimuxia.select').select(items, {
      prompt = 'Pull request to review:',
      format_item = function(item)
        return item.label or ('%s#%d  %s  (%s%s)'):format(item.name, item.number, item.title, pr.state(item),
          item.own and '' or ', waits for your review')
      end,
    }, function(item)
      if not item or view.tree ~= tree or not reset(tree) then return end
      tree.pr, tree.pr_data, tree.scanned, tree.error, tree.reason = item.url and item, nil, nil, nil, nil
      if tree.pr then item.machine = tree.machine end
      load(view, tree)
    end)
  end)
  draw(tree)
end

load = function(view, tree, save)
  if tree.pr then return load_pr(view, tree) end
  run(view, tree, 'scan', scan_command(tree.folder, tree.any and 0 or max_repos, tree.nested, 4), function(result, err)
    if result and result.code ~= 0 then err = scan_errors[result.code] or vim.trim(result.stderr) end
    tree.error, tree.reason = err, nil
    if not err then
      tree.scanned = parse_scan(result.stdout)
      tree.repos = tree.scanned.repos
      use_notes(view, tree, tree.scanned.root)
      if not tree.any then tree.reason = scope_problem(tree.scanned) end
      if save and tree.key and save_folder(tree.key, tree.scanned.root) then tree.saved = true end
    end
    -- Only a folder that is too big makes the scan time out or exceed the output limit.
    local ask = tree.reason or result and (result.code == 3 or result.code == 5)
      or err and vim.startswith(err, 'Command ')
    draw(tree)
    if ask and api.nvim_get_current_win() == view.win then choose_folder(view, tree) end
    show_first(view, tree)
  end)
  draw(tree)
end

-- A terminal line follows its terminal, a workspace line uses the folder of the workspace.
local function folder_of(row, terminals)
  local term, space = row.term, row.space
  if not term and space then
    if type(space.folder) == 'string' and space.folder ~= '' then return space.folder end
    local prefix = row.machine == '' and '' or row.machine .. '/'
    spaces.each(space, function(id) term = term or terminals[prefix .. id] end)
  end
  return term and spaces.cwd(term)
end

-- Sets where new terminals of the workspace start, and the folder of its diff.
function M.set_folder(view, row)
  local cwd = folder_of(row, view.terminals or {})
  local name = row.tab and row.space.name or row.name
  if type(name) ~= 'string' or name == '' then name = 'this workspace' end
  local function report(err) vim.notify('Vimuxia: ' .. err, vim.log.levels.ERROR) end
  local function use(folder)
    core.exec(row.machine, { 'sh', '-c', resolve, 'sh', folder }, function(result, err)
      if err or result.code ~= 0 then return report(err or scan_errors[3] .. ': ' .. folder) end
      local path = result.stdout:gsub('\n$', '')
      spaces.set_folder(row, path, function(reason)
        if reason then return report(reason) end
        if save_folder(row.machine .. '/' .. row.space.id, path) then
          vim.notify(('Vimuxia: the folder of %s is now %s'):format(name, path), vim.log.levels.INFO)
        end
      end)
    end)
  end
  local function list(from)
    if view.searching then return end
    view.searching = true
    vim.notify('Vimuxia: searching folders for ' .. name, vim.log.levels.INFO)
    core.exec(row.machine, scan_command(from, -1, true, 6), function(result, err)
      view.searching = nil
      if err then report(err) end
      if api.nvim_get_current_buf() ~= view.buf then return end
      pick(row.machine, result and result.code == 0 and parse_scan(result.stdout) or {}, {}, {
        prompt = ('Folder for %s and its new terminals:'):format(name),
        default = cwd,
        ticket = ticket_of(name) or ticket_of(cwd or ''),
        home = from ~= '~' and function() list('~') end,
        use = use,
      })
    end)
  end
  list(cwd and cwd ~= '' and cwd ~= '/' and cwd or '~')
end

function M.open(view, row, opts)
  opts = opts or {}
  view.diff_pending = nil
  local sidebar = require('vimuxia.sidebar')
  -- A tab line has no saved folder: it always follows its terminal.
  local key = row.space and not row.tab and row.machine .. '/' .. row.space.id
  local saved = key and not opts.folder and saved_folders()[key] or nil
  local cwd = opts.folder or folder_of(row, view.terminals or {})
  if row.machine == '' and opts.cwd then
    cwd = cwd or opts.cwd
    if not cwd:match('^[~/]') then cwd = vim.fs.normalize(vim.fs.joinpath(opts.cwd, cwd)) end
  end
  local folder = saved or cwd
  if type(folder) ~= 'string' or folder == '' then
    vim.notify('Vimuxia: no folder to compare here', vim.log.levels.INFO)
    return
  end
  local buf = api.nvim_create_buf(false, true)
  local tree = {
    buf = buf, win = view.win, machine = row.machine, key = key, row = row,
    folder = folder, cwd = cwd and cwd ~= '' and cwd or folder,
    saved = saved ~= nil, any = saved ~= nil, nested = opts.nested,
    rows = {}, collapsed = {}, jobs = {}, width = api.nvim_win_get_width(view.win),
  }
  view.tree = tree
  vim.bo[buf].bufhidden = 'wipe'
  -- The hidden workspace list owns the Core subscription.
  vim.bo[view.buf].bufhidden = 'hide'
  api.nvim_win_set_buf(view.win, buf)
  api.nvim_win_set_width(view.win, width)

  function tree.run(...) run(view, tree, ...) end
  function tree.back() sidebar.focus(view, view.agents) end
  function tree.switch()
    side_by_side = not side_by_side
    draw(tree)
    if tree.diff then tree.diff.reopen() end
  end
  function tree.annotations() annotations.edit_all(tree.notes) end
  function tree.comments()
    if tree.pr_data then return pr.show_all(tree.pr_data.comments) end
    vim.notify('Vimuxia: press p to choose a pull request first', vim.log.levels.INFO)
  end
  local function submit()
    if not tree.pr_data then return tree.comments() end
    pr.submit(tree.run, tree.pr, tree.pr_data, tree.notes,
      function() if view.tree == tree then load(view, tree) end end)
  end
  local function annotate()
    local item = tree.rows[api.nvim_win_get_cursor(0)[1]]
    if tree.notes and item and item.path then
      return annotations.edit(tree.notes, annotations.target(item.path))
    end
    vim.notify('Vimuxia: select a file, a folder or the DIFF line', vim.log.levels.INFO)
  end
  local function enter()
    local item = tree.rows[api.nvim_win_get_cursor(0)[1]]
    if not item then return end
    if item.action then return item.action() end
    if item.file then return open_file(view, tree, item.file, true) end
    tree.collapsed[item.key] = not tree.collapsed[item.key] or nil
    draw(tree)
  end
  local map = sidebar.prepare(view, buf, function()
    local item = tree.rows[api.nvim_win_get_cursor(0)[1]]
    -- Moving to a file already previews it.
    if item and not item.file then enter() end
  end)
  map('<CR>', 'Go to the diff, or use the selected line', enter)
  api.nvim_create_autocmd('CursorMoved', { buffer = buf, callback = function() preview(view, tree) end })
  map('D', 'Back to workspaces', tree.back)
  map('<BS>', 'Back to workspaces', tree.back)
  map('s', 'Switch between side by side and inline', tree.switch)
  map('a', 'Annotate file or folder, or the entire diff on the DIFF line', annotate)
  map('A', 'Open all annotations', tree.annotations)
  map('y', 'Copy all annotations', function() annotations.copy(tree.notes) end)
  map('S', 'Send all annotations to an agent', function()
    annotations.send(tree.notes, sidebar.agents(view, row))
  end)
  map('r', 'Scan again', function() load(view, tree) end)
  map('f', 'Choose the folder for this workspace', function()
    if not tree.pr then return choose_folder(view, tree) end
    vim.notify('Vimuxia: press p and choose Local changes first', vim.log.levels.INFO)
  end)
  map('p', 'Choose a pull request, or the local changes', function() choose_pr(view, tree) end)
  map('C', 'Read the open review comments', tree.comments)
  map('P', 'Publish annotations as a review on GitHub', submit)
  map('q', 'Close sidebar', function() sidebar.close(view) end)
  api.nvim_create_autocmd('BufWipeout', {
    buffer = buf, once = true,
    callback = function()
      if view.tree ~= tree then return end
      view.tree = nil
      annotations.detach(tree.notes)
      cancel(tree)
      vim.schedule(function()
        if api.nvim_buf_is_valid(view.buf) then api.nvim_buf_delete(view.buf, { force = true }) end
        close_diff(tree)
      end)
    end,
  })
  load(view, tree)
end

function M.close(view)
  local tree = view.tree
  if not reset(tree) then return false end
  view.tree = nil
  api.nvim_win_set_buf(view.win, view.buf)
  vim.bo[view.buf].bufhidden = 'wipe'
  api.nvim_win_set_width(view.win, tree.width)
  return true
end

return M
