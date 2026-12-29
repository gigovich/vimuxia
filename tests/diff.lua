-- Run: nvim --clean --headless --cmd 'set rtp+=.' -l tests/diff.lua (needs git)
local api = vim.api
vim.o.columns, vim.o.lines = 160, 40
local tmp = vim.uv.fs_realpath(vim.fn.tempname():match('.*/')) .. '/vimuxia-test'
vim.env.GIT_CONFIG_GLOBAL = '/dev/null'
local stdpath = vim.fn.stdpath
vim.fn.stdpath = function(what) return what == 'state' and tmp .. '/state' or stdpath(what) end

local function sh(script)
  local out = vim.system({ 'sh', '-ec', script, 'sh', tmp }, { text = true }):wait()
  assert(out.code == 0, out.stderr)
end
local function eq(expected, actual)
  assert(vim.deep_equal(expected, actual), 'expected ' .. vim.inspect(expected) .. '\ngot ' .. vim.inspect(actual))
end

sh([[
rm -rf "$1"; mkdir -p "$1"; cd "$1"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
init() { git init -q -b main "$1"; cd "$1"; mkdir -p src/deep; echo one > src/deep/a.lua; echo gone > del
  printf 'x\0y' > bin; printf 'l\r\n' > crlf; git add .; git commit -qm1; git checkout -qb feature; }
(init one; echo two >> src/deep/a.lua; git commit -qam2; git rm -q del; echo s > staged;
  git add staged; echo p > tool.py
  printf 'x\0z' > bin; printf 'l\r\nm\r\n' > crlf; echo n > end; echo n > 'sp é'; echo n > "$(printf 'we\nird')")
(init clean)
(init long; seq 40 > n; git add n; git commit -qm2; git update-ref refs/heads/main HEAD; sed 's/^20$/new/' n > m; mv m n)
mkdir many; (cd many; init a; echo x > x); (cd many; init b; echo x > x); git init -q many/b/inner; echo x > many/b/inner/y
git init -q home/Library/hidden; git init -q home/b; git init -q home/b/w/t/x/uptime
(git init -q -b main trees/repos/r; mkdir trees/ABC-7-logs; cd trees/repos/r; git commit -q --allow-empty -m1
  git worktree add -q ../../node-18/.codex/ABC-7-fix/r; git worktree add -q ../../gone; rm -r ../../gone)
mkdir wide; for i in 1 2 3 4 5 6 7 8 9 10 11; do git init -q wide/$i; done
git init -q outer; mkdir outer/tasks; (cd outer/tasks; init c; echo x > x)
git init -q -b main mainline; (cd mainline; git commit -q --allow-empty -m1
  git update-ref refs/remotes/origin/main HEAD; echo x > unpushed; git add .; git commit -qm2)
git init -q empty; echo x > empty/x
mkdir task; for i in 1 2; do (cd task; init t$i; git checkout -qb me/abc-$i-x; echo x > x); done
(cd task; init t3; git checkout -qb fix-3rd-party)
mkdir broken; echo 'gitdir: /nosuch' > broken/.git
(init moved; mkdir ../outside; echo secret > ../outside/a.lua; rm -r src/deep; ln -s ../../outside src/deep)
(init bom; printf '\357\273\277one\n' > b; git add b; git commit -qm2;
  git update-ref refs/heads/main HEAD; echo two >> b)
cat > hc <<'HC'
#!/bin/sh
machine=
while [ $# -gt 0 ]; do
  case $1 in
    exec) shift ;;
    --json) shift ;;
    --on) machine=$2; shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
if [ -n "$machine" ]; then
  printf '{"error":{"message":"unknown machine: %s"}}\n' "$machine" >&2
  exit 1
fi
if [ "${O:-}" = true ]; then
  printf '%s\n' '{"code":0,"stdout":"","stderr":"","truncated":false,"timed_out":true}'
  exit 0
fi
if [ "${T:-}" = true ]; then
  printf '%s\n' '{"code":0,"stdout":"","stderr":"","truncated":true,"timed_out":false}'
  exit 0
fi
out=$(mktemp) || exit 1
err=$(mktemp) || exit 1
trap 'rm -f "$out" "$err"' 0 HUP INT TERM
"$@" >"$out" 2>"$err"
code=$?
b64out=$(base64 <"$out" | tr -d '\n')
b64err=$(base64 <"$err" | tr -d '\n')
printf '{"code":%s,"stdout":"%s","stderr":"%s","truncated":false,"timed_out":false}\n' "$code" "$b64out" "$b64err"
HC
chmod +x hc
]])

local core = require('vimuxia.herdr')
core.bin = tmp .. '/hc'
local terminals, spaces, push, stopped = {}, {}, nil, false
local function workspace(id, live, folder)
  terminals[id] = { address = id, argv = { 'sh' }, labels = {}, turn = 0, cwd = '/', foreground = { cwd = live } }
  spaces[#spaces + 1] = { id = 's' .. id, name = id, folder = folder or live,
    tabs = { { id = 'tab' .. id, root = { content = { terminal = id } } } } }
end
for _, name in ipairs({ 'one', 'clean', 'many', 'wide', 'outer/tasks', 'mainline', 'empty', 'nosuch',
  'broken', 'moved', 'bom', 'task', 'long' }) do
  workspace(name:gsub('/', '-'), tmp .. '/' .. name)
end
workspace('deep', tmp .. '/one/src/deep')
workspace('split', tmp .. '/clean', tmp .. '/one')
core.subscribe = function(on_change, on_layout)
  push = function() on_change(terminals) end
  vim.schedule(function() on_layout() push() end)
  return function() stopped = true end
end
local written
core.call = function(method, params, callback)
  if method == 'doc.set' then written = params end
  vim.schedule(function()
    callback(method == 'machine.list' and { machines = {} } or { version = 1, value = { spaces = spaces } })
  end)
end

local state = tmp .. '/state/vimuxia/diff-folders.json'
local function choose(keys, path)
  local chosen, warned, notify = nil, nil, vim.notify
  vim.notify = function(text) warned = text end
  api.nvim_feedkeys(vim.keycode(keys), 't', false)
  require('vimuxia.select').select({ 'Type a path…', 'work/ghostty', 'work/gigovich/one', 'my dir/x', 'same', 'same' }, {
    prompt = 'Folder:', format_item = tostring, path = path,
  }, function(item) chosen = item or 'none' end)
  vim.notify = notify
  return chosen, warned
end
eq('work/ghostty', (choose('ghost<Tab><CR>')))
eq({ 'none', 'Vimuxia: no "ghost" in the list; press Tab to choose a match' }, { choose('ghost<CR>') })
vim.o.wildmode = 'longest,list'
eq('work/ghostty', (choose('work<Tab><CR>')))
eq('none', (choose('gho<C-c>')))
eq('longest,list', vim.o.wildmode)
vim.cmd('set wildmode&')
eq('my dir/x', (choose('my di<Tab><CR>')))
eq('same', (choose('same #6<CR>')))
eq('none', (choose('<CR>')))
eq('none', (choose('gho<Esc>')))
local typed
eq(nil, (choose('~/else<CR>', function(text) typed = text end)))
eq('~/else', typed)

local asked
vim.ui.select = function(items, opts, choice) asked = { items = items, prompt = opts.prompt, choice = choice, snacks = opts.snacks } end
local function labels_of(list) return vim.tbl_map(function(item) return item.label end, list.items) end
local function labels() return labels_of(asked) end

local vimuxia = require('vimuxia')
local home = api.nvim_get_current_buf()
local content = api.nvim_get_current_win()
api.nvim_buf_set_lines(home, 0, -1, false, { 'home' })
vimuxia.open()
local side = api.nvim_get_current_win()
local function lines(win) return api.nvim_buf_get_lines(api.nvim_win_get_buf(win or side), 0, -1, false) end
local function find(pattern)
  for i, line in ipairs(lines()) do if line:find(pattern) then return i end end
end
local function wait(check, what)
  if not vim.wait(10000, check, 10) then error('timeout: ' .. what .. '\n' .. table.concat(lines(), '\n')) end
end
local function press(keys) api.nvim_feedkeys(vim.keycode(keys), 'xt', false) end
local function go(pattern)
  api.nvim_set_current_win(side)
  api.nvim_win_set_cursor(side, { assert(find(pattern), 'no line ' .. pattern), 0 })
end
local function tree(name)
  wait(function() return find(' ' .. name .. '%f[%s%z]') end, 'list')
  go(' ' .. name .. '%f[%s%z]')
  local at = api.nvim_win_get_cursor(side)[1]
  press('D')
  wait(function() return not find('Loading') end, 'scan')
  return at
end
local function body() return vim.list_slice(lines(), 7) end
local function diff_windows()
  return vim.tbl_filter(function(win) return vim.wo[win].diff end, api.nvim_tabpage_list_wins(0))
end
local function open(pattern)
  go(pattern)
  press('<CR>')
  wait(function() return #diff_windows() == 2 and api.nvim_get_current_win() ~= side end, 'diff')
end

local list = api.nvim_win_get_buf(side)
local list_width = api.nvim_win_get_width(side)
local at = tree('one')
eq({ ' ← Workspaces', ' ⇄ View: side by side  [s]', ' ✎ Annotations: 0  [A]', ' DIFF one', ' Local, vs main', '', ' ▾ src/deep', '   M a.lua', ' M bin', ' M crlf',
  ' D del', ' ? end', ' ? sp é',
  ' A staged', ' ? tool.py', ' ? we ird' }, lines())
eq(40, api.nvim_win_get_width(side))
eq(8, api.nvim_win_get_cursor(side)[1])

local function inline(buf)
  local added, removed, ns = {}, {}, api.nvim_get_namespaces()['vimuxia.inline']
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buf or api.nvim_win_get_buf(content), ns, 0, -1, { details = true })) do
    if mark[4].line_hl_group then
      for line = mark[2], mark[4].end_row do added[#added + 1] = mark[4].line_hl_group .. line + 1 end
    end
    for _, line in ipairs(mark[4].virt_lines or {}) do
      removed[#removed + 1] = (mark[4].virt_lines_above and '^' or '') .. mark[2] + 1 .. vim.trim(line[1][1])
    end
  end
  return { added, removed }
end
local function inline_open(pattern, text)
  go(pattern)
  press('<CR>')
  wait(function() return api.nvim_get_current_win() ~= side and lines(content)[1] == text end, 'inline ' .. pattern)
end
wait(function() return #diff_windows() == 2 end, 'default view')
go('View: side by side')
press('<CR>')
assert(find('View: inline'))
eq(find('View'), api.nvim_win_get_cursor(side)[1])
wait(function() return lines(content)[1] == 'one' end, 'inline preview')
eq(side, api.nvim_get_current_win())
eq(2, #api.nvim_tabpage_list_wins(0))
eq({ { 'DiffAdd2' }, {} }, inline())
inline_open('del', 'gone')
eq({ { 'DiffDelete1' }, {} }, inline())
inline_open('a%.lua', 'one')
local edited_file = api.nvim_get_current_buf()
eq(tmp .. '/one/src/deep/a.lua', api.nvim_buf_get_name(0))
eq(2, api.nvim_win_get_cursor(0)[1])
api.nvim_buf_set_lines(0, 0, -1, false, { 'x', 'two', 'three' })
api.nvim_exec_autocmds('TextChanged', { buffer = 0 })
eq({ { 'DiffAdd1', 'DiffAdd2', 'DiffAdd3' }, { '^1one' } }, inline())
api.nvim_buf_set_lines(0, 0, -1, false, { 'zero', 'one', 'two' })
api.nvim_exec_autocmds('TextChanged', { buffer = 0 })
eq({ { 'DiffAdd1', 'DiffAdd3' }, {} }, inline())
local long = vim.fn.map(vim.fn.range(1, 40), 'string(v:val)')
long[20] = 'one'
api.nvim_buf_set_lines(0, 0, -1, false, long)
api.nvim_exec_autocmds('TextChanged', { buffer = 0 })
eq(-1, vim.fn.foldclosed(1))
api.nvim_buf_set_lines(0, 0, -1, false, { 'zero', 'one', 'two' })
api.nvim_exec_autocmds('TextChanged', { buffer = 0 })
press('<BS>')
eq(side, api.nvim_get_current_win())
api.nvim_set_current_win(content)
press('gg]c')
eq(3, api.nvim_win_get_cursor(0)[1])
press('[c')
eq(1, api.nvim_win_get_cursor(0)[1])
api.nvim_buf_set_lines(0, 0, -1, false, { '' })
api.nvim_exec_autocmds('TextChanged', { buffer = 0 })
eq({ {}, { '^1one' } }, inline())
vim.cmd('edit!')
api.nvim_win_set_cursor(0, { 1, 0 })
go('a%.lua')
press('<CR>')
eq(content, api.nvim_get_current_win())
eq(1, api.nvim_win_get_cursor(0)[1])
go('a%.lua')
press('s')
assert(find('View: side by side'))
eq(side, api.nvim_get_current_win())
eq(2, #diff_windows())
eq({ {}, {} }, inline(edited_file))
eq(1, api.nvim_win_get_cursor(content)[1])
press('s')
eq(1, api.nvim_win_get_cursor(content)[1])
local function ours() end
vim.keymap.set('n', ']c', ours, { buffer = edited_file })
go('staged')
press('<CR><CR>')
wait(function() return lines(content)[1] == 's' end, 'double Enter')
eq('staged', vim.fs.basename(api.nvim_buf_get_name(0)))
api.nvim_buf_call(edited_file, function()
  eq(ours, vim.fn.maparg(']c', 'n', false, true).callback)
  eq({}, vim.fn.maparg('[c', 'n', false, true))
  eq({}, vim.fn.maparg('<BS>', 'n', false, true))
end)
vim.cmd('enew | bdelete staged')
api.nvim_set_current_win(side)
press('D')
eq(list, api.nvim_win_get_buf(side))
api.nvim_win_set_buf(content, home)
tree('one')
press('s')
press('D')
local function folds()
  return api.nvim_win_call(content, function()
    return { vim.fn.foldclosedend(1), vim.fn.foldclosed(14), vim.fn.foldclosed(26), vim.fn.foldclosed(27) }
  end)
end
local method = vim.wo[content].foldmethod
vim.wo[content].foldtext = ''
tree('long')
open(' n$')
eq({ 13, -1, -1, 27 }, folds())
local function fold_label(win)
  return api.nvim_win_call(win, function() return vim.fn.foldtextresult(1) end)
end
for _, win in ipairs(diff_windows()) do eq('⋯ unchanged lines: 13  [zo]', fold_label(win)) end
go('View')
press('<CR>')
wait(function() return #diff_windows() == 0 end, 'inline folds')
eq({ 13, -1, -1, 27 }, folds())
eq('⋯ unchanged lines: 13  [zo]', fold_label(content))
api.nvim_win_call(content, function() vim.cmd('1foldopen') end)
api.nvim_exec_autocmds('TextChanged', { buffer = api.nvim_win_get_buf(content) })
eq({ -1, -1, -1, 27 }, folds())
api.nvim_win_set_cursor(content, { 22, 0 })
press('s')
for _, win in ipairs(diff_windows()) do eq(22, api.nvim_win_get_cursor(win)[1]) end
press('D')
eq(method, vim.wo[content].foldmethod)
eq('', vim.wo[content].foldtext)
vim.wo[content].foldtext = nil
vim.cmd('bwipeout ' .. edited_file)
tree('one')
wait(function() return #diff_windows() == 2 end, 'first preview')
eq(side, api.nvim_get_current_win())
eq({ 'one', 'two' }, lines(content))
eq('nofile', vim.bo[api.nvim_win_get_buf(content)].buftype)
eq(0, vim.fn.bufexists(tmp .. '/one/src/deep/a.lua'))
local function move(pattern)
  go(pattern)
  api.nvim_exec_autocmds('CursorMoved', { buffer = api.nvim_win_get_buf(side) })
end
move('staged')
wait(function() return lines(content)[1] == 's' end, 'second preview')
eq(side, api.nvim_get_current_win())
eq(3, #api.nvim_tabpage_list_wins(0))
move('bin')
wait(function() return #diff_windows() == 0 end, 'no preview for a binary file')
eq(home, api.nvim_win_get_buf(content))
move('staged')
wait(function() return lines(content)[1] == 's' end, 'preview before rescan')
vim.fn.writefile({ 'changed' }, tmp .. '/one/staged')
press('r')
wait(function() return lines(content)[1] == 'changed' end, 'preview after rescan')

go('src/deep')
press('<CR>')
assert(not find('a%.lua') and find('▸ src/deep'))
press('<CR>')

open('a%.lua')
local wins = diff_windows()
eq(content, api.nvim_get_current_win())
eq(tmp .. '/one/src/deep/a.lua', api.nvim_buf_get_name(0))
local base = vim.tbl_filter(function(win) return win ~= content end, wins)[1]
eq({ 'one' }, lines(base))
eq({ 'one', 'two' }, lines(content))
for _, win in ipairs(wins) do
  api.nvim_set_current_win(win)
  press('<BS>')
  eq(side, api.nvim_get_current_win())
end
eq(2, #diff_windows())
eq('', vim.fn.maparg('<BS>', 'i'))

open('del')
eq({ '' }, lines(content))
open('end$')
eq({ 'n' }, lines(content))
open('crlf')
eq({ 'l', 'm' }, lines(content))
eq(3, #api.nvim_tabpage_list_wins(0))

local message
vim.notify = function(text) message = text end
go('bin')
press('<CR>')
wait(function() return message end, 'binary message')
assert(message:find('binary'))

go('staged')
push()
api.nvim_exec_autocmds('User', { pattern = 'VimuxiaActiveChanged' })
eq(find('staged'), api.nvim_win_get_cursor(side)[1])
press('D')
eq(list, api.nvim_win_get_buf(side))
eq(at, api.nvim_win_get_cursor(side)[1])
eq(list_width, api.nvim_win_get_width(side))
eq(home, api.nvim_win_get_buf(content))
eq(0, #diff_windows())
eq(2, #api.nvim_tabpage_list_wins(0))
assert(not stopped)

tree('deep')
assert(find('DIFF one'))
press('<BS>')
tree('clean')
eq({ ' No changes' }, body())
go('← Workspaces')
press('<CR>')
eq(list, api.nvim_win_get_buf(side))
tree('mainline')
eq({ ' A unpushed' }, body())
press('D')
tree('empty')
eq({ ' ? x' }, body())
press('D')
tree('outer%-tasks')
eq({ ' ? x' }, body())
press('D')
tree('many')
eq({ ' ▾ a  vs main', '   ? x', ' ▾ b  vs main', '   ? inner', '   ? x' }, body())
press('D')
tree('wide')
eq({ ' ← Workspaces', ' ⇄ View: side by side  [s]', ' ✎ Annotations: 0  [A]', ' DIFF wide', ' Local, 11 repos', ' Folder is too wide', ' Press f to choose a folder' }, lines())
assert(asked.prompt:find('too wide'))
eq(14, #asked.items)
press('D')
local real_exec = core.exec
core.exec = function(machine, argv, callback)
  return real_exec(machine, vim.list_extend({ 'env', 'HOME=' .. tmp .. '/home' }, argv), callback)
end
local home_labels = { 'Type a path…', vim.fn.fnamemodify(tmp .. '/home', ':~'), 'b', 'b/w', 'b/w/t', 'b/w/t/x', 'b/w/t/x/uptime' }
asked = nil
tree('nosuch')
wait(function() return asked and asked.prompt:find('not found') end, 'home folders')
eq({ 'Type a path…', 'Search the home folder…' }, labels())
local no_repo = asked
asked = nil
no_repo.choice(no_repo.items[2])
wait(function() return asked end, 'home folders')
eq(home_labels, labels())
eq('b', (function()
  local item = { item = asked.items[3] }
  asked.snacks.transform(item)
  return item.text
end)())
asked = nil
press('f')
api.nvim_set_current_win(content)
wait(function() return not find('Loading') end, 'home folders')
eq(nil, asked)
api.nvim_set_current_win(side)
core.exec = real_exec
press('D')
core.exec = function(machine, argv, callback)
  return real_exec(machine, vim.list_extend({ 'env', 'HOME=' .. tmp .. '/trees' }, argv), callback)
end
workspace('ABC-7', tmp .. '/trees/ABC-7-logs')
push()
vimuxia.open()
asked = nil
tree('ABC%-7')
wait(function() return asked end, 'task folder without repositories')
no_repo, asked = asked, nil
no_repo.choice(no_repo.items[vim.fn.index(labels_of(no_repo), 'Search the home folder…') + 1])
wait(function() return asked end, 'worktrees')
eq({ 'Type a path…', 'node-18/.codex/ABC-7-fix', 'node-18/.codex/ABC-7-fix/r' }, vim.list_slice(labels(), 1, 3))
assert(vim.tbl_contains(labels(), 'repos/r') and not vim.tbl_contains(labels(), 'gone'))
core.exec = real_exec
press('D')
tree('broken')
eq({ ' broken: broken repo' }, body())
press('D')

tree('moved')
open('a%.lua')
eq({ '' }, lines(content))
api.nvim_set_current_win(side)
press('D')
tree('bom')
open(' b$')
base = vim.tbl_filter(function(win) return win ~= content end, diff_windows())[1]
eq({ 'one' }, lines(base))
eq({ 'one', 'two' }, lines(content))
api.nvim_set_current_win(side)
press('D')

local function answer(label)
  wait(function() return asked end, 'question')
  local i = vim.fn.index(labels(), label) + 1
  assert(i > 0, 'no answer ' .. label)
  local choice = asked
  asked = nil
  choice.choice(choice.items[i])
  wait(function() return not find('Loading') end, 'scan')
end
local function path(name) return vim.fn.fnamemodify(tmp .. '/' .. name, ':~') end
asked = nil
tree('task')
eq(' Mixed tickets: ABC-1, ABC-2', lines()[6])
assert(find('t1') and find('t2'))
eq({ 'Show this diff once anyway', 'Type a path…', vim.fn.fnamemodify(tmp, ':~'), path('task'), 't1', 't2', 't3' }, labels())
answer('Show this diff once anyway')
eq(nil, asked)
assert(find('t1') and not find('Mixed'))
press('D')
tree('task')
assert(find('Mixed'))
answer(path('task'))
eq(' Local, 3 repos, saved', lines()[5])
press('D')
asked = nil
tree('task')
eq(nil, asked)
eq(' Local, 3 repos, saved', lines()[5])
press('f')
answer('t1')
assert(find('DIFF t1') and find('saved'))
local slow_exec, notify, warned = core.exec, vim.notify, nil
core.exec = function(_, _, callback) return slow_exec('', { 'true' }, function() callback(nil, 'Command timed out') end) end
vim.notify = function(text) warned = text end
press('f')
press('f')
eq(nil, asked)
wait(function() return asked end, 'failed search')
eq('Vimuxia: Command timed out', warned)
eq('Search the home folder…', labels()[3])
core.exec, vim.notify, asked = slow_exec, notify, nil
press('f')
wait(function() return asked end, 'workspace folders')
assert(vim.tbl_contains(labels(), 't3'))
answer(path('task'))
press('f')
vim.ui.input = function(_, done) done(tmp .. '/nowhere') end
answer('Type a path…')
assert(find('Folder not found'))
wait(function() return asked end, 'question')
assert(vim.tbl_contains(labels(), 't1'))
press('r')
asked = nil
press('f')
assert(asked and find('Loading'))
wait(function() return not find('Loading') end, 'scan')
assert(find('Folder not found'))
press('D')
tree('task')
eq(' Local, 3 repos, saved', lines()[5])
asked = nil
press('f')
answer('Forget the saved folder')
assert(find('Mixed'))
press('D')
vim.fn.mkdir(tmp .. '/state/vimuxia', 'p')
vim.fn.writefile({ '{"/other": "/kept"}' }, state)
tree('task')
answer(path('task'))
eq({ ['/other'] = '/kept', ['/stask'] = tmp .. '/task' }, vim.json.decode(vim.fn.readfile(state)[1]))
press('D')
local info = vim.notify
vim.notify = function() end
local function set_folder(label)
  go(' task%f[%s%z]')
  asked, written = nil, nil
  press('cc')
  wait(function() return asked end, 'workspace folders')
  eq({ 'Type a path…', 'Search the home folder…' }, vim.list_slice(labels(), 1, 2))
  assert(vim.tbl_contains(labels(), 't3'))
  eq('Folder for task and its new terminals:', asked.prompt)
  local choice = asked
  choice.choice(choice.items[vim.fn.index(labels(), label) + 1])
end
set_folder('t2')
wait(function() return vim.json.decode(vim.fn.readfile(state)[1])['/stask'] == tmp .. '/task/t2' end, 'saved')
eq(tmp .. '/task/t2', written.value.spaces[12].folder)
eq(1, written.version)
spaces[12].folder = tmp .. '/task'
vim.ui.input = function(_, done) done(tmp .. '/nowhere') end
local failure
vim.notify = function(text, level) if level == vim.log.levels.ERROR then failure = text end end
set_folder('Type a path…')
wait(function() return failure end, 'missing folder')
assert(failure:find('Folder not found'))
eq(nil, written)
asked = nil
press('c')
press('D')
wait(function() return not find('Loading') end, 'scan')
vim.wait(1000)
eq(nil, asked)
press('D')
vim.notify = info
terminals.task.foreground.cwd, terminals.task.cwd, spaces[12].folder = '', '', ''
eq('stask', spaces[12].id)
tree('task')
press('f')
message = nil
answer('Forget the saved folder')
eq(list, api.nvim_win_get_buf(side))
assert(message:find('no folder to compare'))
terminals.task.foreground.cwd = tmp .. '/task'
vim.fn.writefile({ '{"/other": "/ke' }, state)
tree('task')
answer(path('task'))
eq({ '{"/other": "/ke' }, vim.fn.readfile(state .. '.bad'))
press('D')
vim.fn.delete(tmp .. '/state', 'rf')
vim.fn.writefile({}, tmp .. '/state')
tree('task')
message = nil
answer(path('task'))
assert(message:find('cannot save') and find('t1') and not find('saved'))
press('D')
vim.fn.delete(tmp .. '/state')
vim.fn.mkdir(tmp .. '/state/vimuxia', 'p')

local exec = core.exec
core.exec = function(machine, argv, callback)
  return exec(machine, vim.list_extend({ 'env', 'HOME=' .. tmp .. '/many' }, argv), callback)
end
tree('many')
assert(find('too wide'))
vim.ui.input = function(_, done) done('~/b') end
answer('Type a path…')
eq({ ' ← Workspaces', ' ⇄ View: side by side  [s]', ' ✎ Annotations: 0  [A]', ' DIFF b', ' Local, vs main, saved' }, vim.list_slice(lines(), 1, 5))
asked = nil
press('f')
answer('Forget the saved folder')
press('D')

core.exec = function(_, argv, callback) return exec('', argv, callback) end
local view_row = { machine = 'fake', space = spaces[1], term = terminals.one }
local real_open = require('vimuxia.diff').open
require('vimuxia.diff').open = function(view) real_open(view, view_row) end
tree('one')
assert(find('fake, vs main'))
open('a%.lua')
eq({ 'one', 'two' }, lines(content))
eq('nofile', vim.bo.buftype)
assert(not vim.bo.modifiable)
require('vimuxia.diff').open, core.exec = real_open, exec
api.nvim_set_current_win(side)
press('D')

api.nvim_set_current_win(content)
vim.cmd('rightbelow vsplit')
local right = api.nvim_get_current_win()
api.nvim_win_set_width(right, 30)
api.nvim_set_current_win(content)
vim.cmd('edit ' .. tmp .. '/alternate')
api.nvim_win_set_buf(content, home)
local function widths() return { api.nvim_win_get_width(content), api.nvim_win_get_width(right) } end
local before, alternate = widths(), vim.fn.bufnr('#')
tree('one')
wait(function() return #diff_windows() == 2 end, 'preview')
core.exec = function(_, _, callback) vim.schedule(function() callback(nil, 'lost') end) end
message = nil
move('staged')
wait(function() return message end, 'preview error')
eq(0, #diff_windows())
core.exec = function(machine, argv, callback)
  return exec(machine, argv, function(...)
    api.nvim_set_current_win(content)
    callback(...)
    message = 'dropped'
  end)
end
message = nil
move('a%.lua')
wait(function() return message end, 'dropped preview')
core.exec = exec
move('a%.lua')
wait(function() return #diff_windows() == 2 end, 'preview after a dropped one')
press('D')
eq(before, widths())
api.nvim_set_current_win(content)
eq(alternate, vim.fn.bufnr('#'))
api.nvim_win_close(right, true)

tree('empty')
wait(function() return #diff_windows() == 2 end, 'preview')
vim.fn.delete(tmp .. '/empty/x')
press('r')
wait(function() return find('No changes') end, 'empty rescan')
eq(0, #diff_windows())
press('D')
sh('echo x > "$1/empty/x"')

local function exec_error(machine)
  local done, err
  core.exec(machine, { 'true' }, function(_, reason) done, err = true, reason end)
  wait(function() return done end, 'exec')
  return err
end
assert(exec_error('nosuchmachine'):find('unknown machine'))
vim.env.T, vim.env.O = 'true', 'false'
eq('Command output is too large', exec_error(''))
vim.env.T, vim.env.O = 'false', 'true'
eq('Command timed out', exec_error(''))
vim.env.T, vim.env.O = nil, nil

tree('one')
local tree_ns = api.nvim_get_namespaces()['vimuxia.diff']
local function marks() return #api.nvim_buf_get_extmarks(0, tree_ns, 0, -1, {}) end
local count = marks()
go('src/deep')
press('<CR><CR>')
eq(count, marks())
press('D')

vim.bo[home].bufhidden = 'wipe'
tree('one')
open('a%.lua')
api.nvim_set_current_win(side)
press('D')
eq(home, api.nvim_win_get_buf(content))
eq('wipe', vim.bo[home].bufhidden)
vim.bo[home].bufhidden = ''

local function history()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  api.nvim_win_set_buf(content, buf)
  return buf
end
local old = history()
tree('one')
open('crlf')
vim.cmd('enew')
api.nvim_set_current_win(side)
press('D')
assert(not api.nvim_buf_is_valid(old))
api.nvim_win_set_buf(content, home)

vim.o.hidden = false
api.nvim_create_autocmd('FileType', { pattern = 'python', command = 'setlocal spell' })
api.nvim_create_autocmd('BufReadPost', { pattern = 'staged', once = true, command = 'throw "unreadable"' })
tree('one')
message = nil
go('staged')
press('<CR>')
wait(function() return message end, 'load error')
assert(message:find('unreadable'))
eq(home, api.nvim_win_get_buf(content))
open('tool%.py')
assert(vim.wo.spell)
api.nvim_buf_set_lines(0, 0, 1, false, { 'unsaved' })
local tool = api.nvim_get_current_buf()
api.nvim_set_current_win(side)
press('D')
eq(list, api.nvim_win_get_buf(side))
eq(home, api.nvim_win_get_buf(content))
assert(vim.bo[tool].modified)
vim.o.hidden = true

vimuxia.open()
eq(2, #api.nvim_tabpage_list_wins(0))
eq(list, api.nvim_win_get_buf(side))

tree('one')
open('a%.lua')
api.nvim_buf_set_lines(0, 0, 1, false, { 'unsaved' })
local edited = api.nvim_get_current_buf()
api.nvim_set_current_win(side)
press('q')
wait(function() return not api.nvim_buf_is_valid(list) end, 'list removed')
eq({ content }, api.nvim_tabpage_list_wins(0))
eq(home, api.nvim_win_get_buf(content))
assert(stopped and vim.bo[edited].modified)

vimuxia.open()
side = api.nvim_get_current_win()
tree('one')
press('D')
vimuxia.toggle()
eq({ content }, api.nvim_tabpage_list_wins(0))

vimuxia.open()
side, stopped = api.nvim_get_current_win(), false
tree('one')
open('a%.lua')
api.nvim_win_close(0, true)
open('crlf')
api.nvim_set_current_win(side)
press('q')
wait(function() return stopped end, 'Core disconnected')

vim.cmd('runtime plugin/vimuxia.lua')
local function command(text)
  vim.cmd(text)
  side = vim.fn.win_getid(1)
  wait(function() return find('DIFF') and not find('Loading') end, text)
end
content = api.nvim_get_current_win()
vim.cmd.lcd(tmp .. '/clean')
command('VimuxiaDiff')
assert(find('DIFF clean') and find('No changes'))
press('D')
api.nvim_set_current_win(content)
vim.cmd.lcd(tmp .. '/many')
command('VimuxiaDiff')
assert(find('DIFF many'))
api.nvim_set_current_win(content)
command('VimuxiaDiff a')
assert(find('DIFF a') and find('x$'))
press('D')
require('vimuxia.terminal').active = 'one'
api.nvim_set_current_win(content)
command('VimuxiaDiff')
assert(find('DIFF one') and find('a%.lua'))
command('VimuxiaDiff ' .. tmp .. '/mainline')
assert(find('DIFF mainline') and find('unpushed'))
press('D')
go(' deep%f[%s%z]')
command('VimuxiaDiff')
assert(find('DIFF one'))
press('D')
local function tab_tree()
  api.nvim_win_set_cursor(side, { find(' split%f[%s%z]') + 1, 0 })
  press('D')
  wait(function() return find('DIFF') and not find('Loading') end, 'tab diff')
end
tree('split')
assert(find('DIFF one'))
press('D')
tab_tree()
assert(find('DIFF clean'))
press('D')
vim.fn.writefile({ vim.json.encode({ ['/ssplit'] = tmp .. '/empty' }) }, state)
tree('split')
assert(find('DIFF empty') and find('saved'))
press('D')
tab_tree()
assert(find('DIFF clean') and not find('saved'))
asked = nil
press('f')
wait(function() return asked end, 'tab folders')
assert(not vim.tbl_contains(labels(), 'Forget the saved folder'))
eq('Folder for this diff:', asked.prompt)
vim.ui.input = function(_, done) done(tmp .. '/one') end
answer('Type a path…')
assert(find('DIFF one') and not find('saved'))
eq({ ['/ssplit'] = tmp .. '/empty' }, vim.json.decode(vim.fn.readfile(state)[1]))
press('D')
vim.fn.writefile({ vim.json.encode({ ['/sone'] = tmp .. '/empty' }) }, state)
go('Local')
press('<CR>')
api.nvim_set_current_win(content)
command('VimuxiaDiff')
assert(find('DIFF empty') and find('saved'))
press('D')
go('Local')
press('<CR>')
command('VimuxiaDiff! ' .. tmp .. '/many/b')
eq({ ' ← Workspaces', ' ⇄ View: side by side  [s]', ' ✎ Annotations: 0  [A]', ' DIFF b', ' Local, 2 repos', '', ' ▾ b  vs main', '   ? inner', '   ? x', ' ▾ inner  vs empty tree' }, vim.list_slice(lines(), 1, 10))
eq({ tmp .. '/many/' }, vim.fn.getcompletion('VimuxiaDiff ' .. tmp .. '/man', 'cmdline'))
vimuxia.toggle()

local subscribe = core.subscribe
core.subscribe = function(_, _, on_close)
  vim.schedule(function() on_close('Core is down') end)
  return function() end
end
message = nil
vim.cmd('VimuxiaDiff')
wait(function() return message end, 'Core error')
assert(message:find('Core is down'))
core.subscribe = subscribe
vimuxia.toggle()

vim.fn.delete(state)
local clipboard = {}
vim.g.clipboard = { name = 'test', copy = { ['+'] = function(text) clipboard = text end, ['*'] = function() end },
  paste = { ['+'] = function() return clipboard end, ['*'] = function() return {} end } }
local answer, question = 3, nil
local confirm, quiet = vim.fn.confirm, vim.notify
vim.fn.confirm = function(text) question = text return answer end
vim.notify = function(text) message = text end
local one = tmp .. '/one'
vim.api.nvim_create_autocmd('FileType', { pattern = 'markdown', command = 'setlocal conceallevel=2' })
local function write(text, keys)
  eq('acwrite', vim.bo.buftype)
  api.nvim_buf_set_lines(0, 0, -1, false, vim.split(text, '\n'))
  press(keys or '<C-s>')
end
local function copied()
  api.nvim_set_current_win(side)
  press('y')
  return table.concat(clipboard, '\n')
end
local function signs(win)
  local ns = api.nvim_get_namespaces()['vimuxia.annotations']
  return vim.tbl_map(function(mark) return mark[2] + 1 end,
    api.nvim_buf_get_extmarks(api.nvim_win_get_buf(win), ns, 0, -1, {}))
end

vimuxia.open()
side = api.nvim_get_current_win()
tree('one')
press('A')
assert(message:find('no annotations yet'))
go('DIFF')
press('a')
write('whole')
eq(side, api.nvim_get_current_win())
assert(find('Annotations: 1') and find('DIFF one  ✎1'))
go('src/deep')
press('a')
write('folder\n\n# /not/a/header')
go('a%.lua')
press('a')
write('file')
eq(' ▾ src/deep  ✎1', lines()[find('src/deep')])
eq('   M a.lua  ✎1', lines()[find('a%.lua')])

open('a%.lua')
local diff_win = api.nvim_get_current_win()
local text = api.nvim_buf_get_lines(0, 0, -1, false)
assert(#text > 1)
eq(1, vim.fn.maparg('ga', 'n', false, true).nowait)
api.nvim_win_set_cursor(0, { 1, 0 })
press('ga')
write('line')
eq(diff_win, api.nvim_get_current_win())
eq({ 1 }, signs(diff_win))
press('Vjga')
write('range')
eq('n', api.nvim_get_mode().mode)
api.nvim_win_set_cursor(0, { 2, 0 })
press('ga')
press('u')
eq({ 'range' }, api.nvim_buf_get_lines(0, 0, -1, false))
assert(not pcall(vim.cmd.buffer, home))
press('q')
local real = api.nvim_get_current_buf()
local prefix = '# ' .. one
local file = prefix .. '/src/deep/a.lua'
local expected = table.concat({ prefix, 'whole', '', prefix .. '/src/deep', 'folder', '', ' # /not/a/header', '',
  file, 'file', '', file .. '[1-2]', 'range', '', file .. '[1]', 'line', '' }, '\n')
eq(expected, copied())

press('A')
eq(0, vim.wo.conceallevel)
local collected = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), '\n')
eq(vim.trim(expected), collected)
write('lost\n' .. collected, ':w<CR>')
assert(message:find('text before the first') and vim.bo.modified)
write(file .. '[1]\nnew line\n\n' .. file .. '[999]\nfar\n', ':w<CR>')
assert(not vim.bo.modified)
press('q')
eq(side, api.nvim_get_current_win())
assert(find('Annotations: 2'))
eq({ 1, #text }, signs(diff_win))
for _ = 1, 2 do
  press('s')
  eq({ 1, #text }, signs(diff_win))
end

press('D')
assert(question:find('not copied: 2') and find('DIFF one'))
press('q')
vimuxia.open()
assert(find('DIFF one'))
press('a')
api.nvim_buf_set_lines(0, 0, -1, false, { 'typing' })
local typing = api.nvim_get_current_win()
api.nvim_set_current_win(side)
press('D')
eq(typing, api.nvim_get_current_win())
assert(message:find('save or close'))
press('<C-s>')

local send, sent = core.send, nil
core.send = function(address, body, callback) sent = { address, body } callback('blocked') end
terminals.clean.template = 'codex'
api.nvim_set_current_win(side)
press('S')
eq(1, #asked.items)
assert(asked.items[1].label:find('codex %(clean%)'))
terminals.one.template = 'claude'
press('S')
eq(1, #asked.items)
assert(asked.items[1].label:find('claude %(one%)'))
asked.choice(asked.items[1])
assert(message:find('cannot send annotations: blocked'))
question = nil
press('D')
assert(question and find('DIFF one'))
core.send = function(address, body, callback) sent = { address, body } callback() end
press('S')
asked.choice(asked.items[1])
eq('one', sent[1])
eq(false, require('vimuxia.annotations').get('', one).dirty)
eq(copied(), sent[2])
local copy = vim.g.clipboard
local function reload(value)
  vim.g.clipboard = value
  vim.g.loaded_clipboard_provider = nil
  vim.cmd('runtime autoload/provider/clipboard.vim')
end
reload({ name = 'broken', copy = { ['+'] = 'false', ['*'] = 'false' }, paste = { ['+'] = 'false', ['*'] = 'false' } })
press('y')
assert(message:find('no working clipboard tool'), message)
eq(sent[2], vim.fn.getreg('"'))
reload(copy)
go('a%.lua')
press('a')
api.nvim_buf_set_lines(0, 0, -1, false, { '' })
press('iuncopied<C-s>')
eq({ 'n', side }, { api.nvim_get_mode().mode, api.nvim_get_current_win() })
asked = nil
press('f')
wait(function() return asked end, 'folder question')
local folders = asked
question = nil
for _, item in ipairs(asked.items) do
  if item.label:find('vimuxia%-test/one$') then folders.choice(item) end
end
wait(function() return find('DIFF one') and not find('Loading') end, 'same folder')
assert(not question and find('Annotations: 3'), vim.inspect({ question, lines() }))
answer = 3
local function use_folder()
  local input = vim.ui.input
  vim.ui.input = function(_, callback) callback(tmp .. '/clean') end
  for _, item in ipairs(folders.items) do if item.label == 'Type a path…' then folders.choice(item) end end
  vim.ui.input = input
end
use_folder()
assert(find('DIFF one') and #diff_windows() == 2)
answer = 2
use_folder()
eq(0, #diff_windows())
press('a')
eq(side, api.nvim_get_current_win())
wait(function() return find('DIFF clean') and not find('Loading') end, 'other folder')
assert(find('Annotations: 0'))
vim.fn.delete(state)
question = nil
press('D')
assert(not question and not find('DIFF'))
eq({}, api.nvim_buf_get_extmarks(real, api.nvim_get_namespaces()['vimuxia.annotations'], 0, -1, {}))
core.send, terminals.one.template, terminals.clean.template = send, nil, nil

tree('one')
assert(find('Annotations: 0'))
open('del')
for _, win in ipairs(diff_windows()) do
  if api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, 1, false)[1] == 'gone' then api.nvim_set_current_win(win) end
end
press('gA')
write('why')
eq(prefix .. '/del[old 1]\nwhy\n', copied())
eq(false, require('vimuxia.annotations').get('', one).dirty)
open('del')
press('ga')
write('right side')
eq(prefix .. '/del\nright side\n\n' .. prefix .. '/del[old 1]\nwhy\n', copied())
go('del')
press('a')
write('changed')
answer, clipboard = 1, {}
press('D')
assert(#clipboard > 0 and not find('DIFF'))

tree('one')
go('del')
press('a')
write('kept')
local retained = require('vimuxia.annotations').get('', one)
assert(type(retained.on_change) == 'function')
vim.cmd.quit()
assert(retained.on_change == nil)
assert(require('vimuxia.annotations').get('', one) == retained)
vimuxia.open()
side = api.nvim_get_current_win()
tree('one')
assert(type(retained.on_change) == 'function')
assert(find('Annotations: 1'))
answer = 2
press('D')
assert(not find('DIFF'))
assert(retained.on_change == nil)
assert(require('vimuxia.annotations').get('', one) ~= retained)
vimuxia.toggle()

local change_at = require('vimuxia.inline').change_at
local old_text, new_text = { 'a', 'b', 'c', 'd', 'e' }, { 'a', 'X', 'Y', 'c', 'e' }
eq({ 2, 3, false }, { change_at(old_text, new_text, 3, false) })
eq({ 2, 2, true }, { change_at(old_text, new_text, 2, true) })
eq({ 4, 4, true }, { change_at(old_text, new_text, 4, false) })
eq({}, { change_at(old_text, new_text, 1, false) })
sh([[
cd "$1"; export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
mkdir -p hub/o bin gh; git init -q --bare -b main hub/o/r.git; git init -q --bare fork/o.git; git init -q -b main seed; cd seed
seq 40 > n; seq 50 90 > old; echo bye > gone; git add .; git commit -qm1; git push -q ../hub/o/r.git main
git clone -q ../hub/o/r.git ../review; git rev-parse HEAD > ../gh/base
sed -e 's/^20$/new/' -e 30d n > m; mv m n; git mv old moved; git rm -q gone; mkdir gone; echo x > gone/x; echo 'sp' > 'a b'; git add .; git commit -qm2
git push -q ../hub/o/r.git HEAD:refs/pull/7/head; git rev-parse HEAD > ../gh/head; echo "$(cat ../gh/head) main" > ../gh/live
cd ../review; git remote rename origin upstream; git remote add origin ../fork/o.git; git checkout -qb feature; echo local > n
cat > ../bin/gh <<'GH'
#!/bin/sh
dir=$(dirname "$0")/../gh
echo "$*" >> "$dir/calls"
pr='{"number":7,"title":"Seven","url":"https://github.com/o/r/pull/7","state":"OPEN","isDraft":true}'
case "$1 $2" in
  'pr view') [ ! -e "$dir/fail" ] || { echo 'gh: please log in' >&2; exit 4; }
    [ ! -e "$dir/none" ] || { echo 'no pull requests found for branch "x"' >&2; exit 1; }
    echo "$pr" ;;
  'pr list') [ -e "$dir/none" ] && echo '[]' || printf '[%s,%s]\n' "$pr" "$(echo "$pr" | sed 's/7/8/g')" ;;
  'api graphql') sed -e "s/BASE/$(cat "$dir/base")/g" -e "s/HEAD/$(cat "$dir/head")/g" -e "s/MINE/$(cat "$dir/mine")/g" "$dir/threads" ;;
  'api --hostname') case "$*" in
      *reviews*) cat > "$dir/posted"; [ ! -e "$dir/reject" ] || { sleep 0.3; echo '{"errors":["bad line"]}'; echo 'gh: rejected (HTTP 422)' >&2; exit 1; } ;;
      *) cat "$dir/live" ;;
    esac ;;
esac
GH
chmod +x ../bin/gh; echo false > ../gh/mine
]])
local function thread(fields)
  return vim.tbl_extend('keep', fields, { isResolved = false, path = 'n', diffSide = 'RIGHT', startLine = vim.NIL,
    startDiffSide = fields.diffSide or 'RIGHT', originalLine = 1, comments = { nodes = { { author = { login = 'ann' }, body = fields.text } } } })
end
vim.fn.writefile(vim.tbl_map(function(nodes)
  return vim.json.encode({ title = 'Seven', state = 'OPEN', isDraft = true,
    viewerDidAuthor = 'MINE', baseRefName = 'main', baseRefOid = 'BASE', headRefOid = 'HEAD',
    author = { login = 'bob' }, reviewThreads = { nodes = nodes } })
end, { { thread({ line = 20, text = 'why\27[201~?\n# /x' }), thread({ line = 20, startLine = 25, text = 'again' }),
  thread({ line = 1, isResolved = true, text = 'done' }),
  thread({ line = 21, startLine = 30, startDiffSide = 'LEFT', text = 'both' }) },
  { thread({ line = 30, startLine = 29, diffSide = 'LEFT', text = 'keep it' }), thread({ line = vim.NIL, text = 'late' }) } }),
  tmp .. '/gh/threads')
sh([[sed -i.bak 's/"MINE"/MINE/g' "$1/gh/threads"]])

core.exec = function(machine, argv, callback)
  return exec(machine, vim.list_extend({ 'env', 'PATH=' .. tmp .. '/bin:' .. vim.env.PATH }, argv), callback)
end
vim.ui.select = function(items, opts, choice)
  asked = { items = items, labels = vim.tbl_map(opts.format_item, items), choice = choice }
end
workspace('review', tmp .. '/review')
vimuxia.open()
side = api.nvim_get_current_win()
tree('review')
local function loaded() return not find('Loading') end
local function pick_pr(i)
  asked = nil
  press('p')
  wait(function() return asked end, 'pull requests')
  asked.choice(asked.items[i])
  wait(loaded, 'pull request')
end
local function flag(name, on)
  if on then vim.fn.writefile({ '' }, tmp .. '/gh/' .. name) else vim.fn.delete(tmp .. '/gh/' .. name) end
end
press('C')
assert(message:find('choose a pull request'))
flag('fail', true)
message = nil
press('p')
wait(function() return message end, 'gh error')
eq('Vimuxia: review: gh: please log in', message)
flag('fail', false)
flag('none', true)
message = nil
press('p')
wait(function() return message end, 'no pull requests')
assert(message:find('no pull requests for'))
flag('none', false)

pick_pr(1)
eq({ 'r#7  Seven  (draft)', 'r#8  Seven  (draft, waits for your review)' }, asked.labels)
eq({ ' ← Workspaces', ' ⇄ View: side by side  [s]', ' ✎ Annotations: 0  [A]', ' ● Open comments: 5  [C]', ' PR #7 Seven',
  ' Local, vs main, draft, by bob', ' The worktree is not at the PR commit', ' ▾ gone', '   A x', ' A a b', ' D gone', ' A moved', ' M n  ●4',
  ' D old' }, lines())
eq('', vim.trim(vim.fn.system({ 'git', '-C', tmp .. '/review', 'for-each-ref', '--format=%(refname)', 'refs/pull' })))
open(' n ')
eq('new', lines(content)[20])
assert(not vim.bo.modifiable)
local pr_ns = api.nvim_get_namespaces()['vimuxia.annotations']
local function comments_at(win)
  return vim.tbl_map(function(mark) return { mark[2] + 1, mark[4].virt_text[1][1] } end,
    api.nvim_buf_get_extmarks(api.nvim_win_get_buf(win), pr_ns, 0, -1, { details = true }))
end
eq({ { 20, ' ● ann: why[201~?  [K]' }, { 21, ' ● ann: both  [K]' } }, comments_at(content))
local old_side = vim.tbl_filter(function(win) return win ~= content end, diff_windows())[1]
eq({ { 29, ' ● ann: keep it  [K]' } }, comments_at(old_side))
api.nvim_win_set_cursor(content, { 20, 0 })
local review = '# ' .. tmp .. '/review'
press('KK')
eq({ review .. '/n[20]', 'ann: why[201~?', ' # /x', '', 'ann: again' }, api.nvim_buf_get_lines(0, 0, -1, false))
press('q')
api.nvim_set_current_win(content)
press('ga')
write('one line')
api.nvim_win_set_cursor(content, { 18, 0 })
press('Vjga')
write('two lines')
api.nvim_win_set_cursor(content, { 1, 0 })
press('ga')
write('far away')
api.nvim_set_current_win(old_side)
api.nvim_win_set_cursor(0, { 30, 0 })
press('ga')
write('removed')
open(' old')
api.nvim_set_current_win(vim.tbl_filter(function(win) return win ~= content end, diff_windows())[1])
press('ggga')
write('renamed')
api.nvim_set_current_win(side)
go('PR #7')
press('a')
write('overall')
answer, question = 3, nil
pick_pr(1)
assert(question:find('not copied: 6') and find('PR #7') and find('Annotations: 6'))
local threads_text = review .. '/n\n(outdated, was on line 1)\nann: late\n\n' .. review
  .. '/n[20]\nann: why[201~?\n # /x\n\nann: again\n\n' .. review .. '/n[21]\nann: both\n\n' .. review
  .. '/n[old 29-30]\nann: keep it\n'
assert(vim.endswith(copied(), threads_text))
assert(vim.startswith(copied(), review .. '\noverall\n'))

local function publish(choice, text)
  answer, question, message = choice, nil, nil
  press('P')
  wait(function() return message and message:find(text) end, text)
end
vim.fn.writefile({ 'other' }, tmp .. '/gh/live')
publish(1, 'has changed')
eq(nil, question)
sh([[echo "$(cat "$1/gh/head") other" > "$1/gh/live"]])
publish(1, 'has changed')
eq(nil, question)
sh([[echo "$(cat "$1/gh/head") main" > "$1/gh/live"]])
flag('reject', true)
publish(3, 'rejected')
assert(message:find('bad line'))
assert(question:find('o/r#7 on GitHub') and question:find('lines: 3. Notes in the review text: 3'), question)
assert(find('Annotations: 6'))
answer, question, message = 2, nil, nil
press('P')
api.nvim_set_current_win(content)
wait(function() return message end, 'left before the question')
assert(message:find('nothing was published') and not question)
api.nvim_set_current_win(side)
press('P')
wait(function() return message:find('submitting') end, 'submission')
question = nil
pick_pr(1)
assert(find('DIFF review') and not question)
wait(function() return message:find('rejected') end, 'late rejection')
pick_pr(1)
assert(find('Annotations: 6'))
flag('reject', false)
flag('posted', false)
answer, question = 4, nil
press('P')
wait(function() return question end, 'question')
vim.wait(200)
eq(0, vim.fn.filereadable(tmp .. '/gh/posted'))
publish(2, 'review submitted')
eq({ commit_id = vim.fn.readfile(tmp .. '/gh/head')[1], event = 'APPROVE',
  body = 'overall\n\n`n[1]`\n\nfar away\n\n`old[old 1]`\n\nrenamed',
  comments = { { path = 'n', body = 'two lines', line = 19, side = 'RIGHT', start_line = 18, start_side = 'RIGHT' },
    { path = 'n', body = 'one line', line = 20, side = 'RIGHT' },
    { path = 'n', body = 'removed', line = 30, side = 'LEFT' } },
}, vim.json.decode(table.concat(vim.fn.readfile(tmp .. '/gh/posted'), '\n')))
wait(loaded, 'reload after the review')
local calls = table.concat(vim.fn.readfile(tmp .. '/gh/calls'), '\n')
for _, call in ipairs({
  'pr list --search review-requested:@me ',
  'api graphql --hostname github.com --paginate --jq .data.repository.pullRequest ',
  '-f owner=o -f name=r -F number=7',
  'api --hostname github.com repos/o/r/pulls/7 --jq ',
  'api --hostname github.com --method POST repos/o/r/pulls/7/reviews --input -',
}) do assert(calls:find(call, 1, true), call) end
assert(find('Annotations: 0'))
publish(3, 'needs a review text')
publish(1, 'no annotations yet')
open(' n ')
eq('new', lines(content)[20])
sh([[cd "$1/seed"; sed -i.bak 1d n; git -c user.name=t -c user.email=t commit -qm3 n
git push -q ../hub/o/r.git HEAD:refs/pull/7/head; git rev-parse HEAD > ../gh/head; echo "$(cat ../gh/head) main" > ../gh/live]])
api.nvim_set_current_win(side)
press('r')
wait(function() return loaded() and lines(content)[19] == 'new' end, 'new commit in the open file')
assert(message:find('the pull request changed'))
open(' D gone')
eq({ '' }, lines(content))
api.nvim_set_current_win(side)
sh([[echo true > "$1/gh/mine"]])
press('r')
wait(loaded, 'own pull request')
answer, question = 2, nil
press('P')
wait(function() return question end, 'question')
vim.wait(200)
assert(not message:find('submitting'))

press('C')
eq(review .. '/n', api.nvim_buf_get_lines(0, 0, 1, false)[1])
press('q')
eq(side, api.nvim_get_current_win())
press('f')
assert(message:find('Local changes first'))
pick_pr(1)
assert(asked.labels[1] == 'Local changes' and find('DIFF review') and find(' M n$') and not find('PR #7'), vim.inspect(lines()))
press('D')
vimuxia.toggle()
core.exec = exec

vim.fn.confirm, vim.notify = confirm, quiet

vim.fn.delete(tmp, 'rf')
print('ok')
