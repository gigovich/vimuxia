-- Run: nvim --clean --headless --cmd 'set rtp+=.' -l tests/diff.lua (needs hc and git)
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
printf '#!/bin/sh\necho "{\\"code\\":0,\\"stdout\\":\\"\\",\\"stderr\\":\\"\\",\\"truncated\\":$T,\\"timed_out\\":$O}"\n' > hc
chmod +x hc
]])

local core = require('vimuxia.herdr')
local terminals, spaces, push, stopped = {}, {}, nil, false
local function workspace(id, live, folder)
  terminals[id] = { address = id, argv = { 'sh' }, labels = {}, turn = 0, cwd = '/', foreground = { cwd = live } }
  spaces[#spaces + 1] = { id = 's' .. id, name = id, folder = folder or '/',
    tabs = { { id = 'tab' .. id, root = { content = { terminal = id } } } } }
end
for _, name in ipairs({ 'one', 'clean', 'many', 'wide', 'outer/tasks', 'mainline', 'empty', 'nosuch',
  'broken', 'moved', 'bom', 'task', 'long' }) do
  workspace(name:gsub('/', '-'), tmp .. '/' .. name)
end
workspace('deep', tmp .. '/one/src/deep')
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
local function labels() return vim.tbl_map(function(item) return item.label end, asked.items) end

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
local function body() return vim.list_slice(lines(), 6) end
local function diff_windows()
  return vim.tbl_filter(function(win) return vim.wo[win].diff end, api.nvim_tabpage_list_wins(0))
end
local function open(pattern)
  go(pattern)
  press('<CR>')
  wait(function() return #diff_windows() == 2 and api.nvim_get_current_win() ~= side end, 'diff')
end

local list = api.nvim_win_get_buf(side)
local at = tree('one')
eq({ ' ← Workspaces', ' ⇄ View: side by side  [s]', ' DIFF one', ' Local, vs main', '', ' ▾ src/deep', '   M a.lua', ' M bin', ' M crlf',
  ' D del', ' ? end', ' ? sp é',
  ' A staged', ' ? tool.py', ' ? we ird' }, lines())
eq(40, api.nvim_win_get_width(side))
eq(7, api.nvim_win_get_cursor(side)[1])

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
tree('long')
open(' n$')
eq({ 13, -1, -1, 27 }, folds())
go('View')
press('<CR>')
wait(function() return #diff_windows() == 0 end, 'inline folds')
eq({ 13, -1, -1, 27 }, folds())
api.nvim_win_call(content, function() vim.cmd('1foldopen') end)
api.nvim_exec_autocmds('TextChanged', { buffer = api.nvim_win_get_buf(content) })
eq({ -1, -1, -1, 27 }, folds())
press('s')
press('D')
eq(method, vim.wo[content].foldmethod)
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
eq(26, api.nvim_win_get_width(side))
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
eq({ ' ← Workspaces', ' ⇄ View: side by side  [s]', ' DIFF wide', ' Local, 11 repos', ' Folder is too wide', ' Press f to choose a folder' }, lines())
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
eq(' Mixed tickets: ABC-1, ABC-2', lines()[5])
assert(find('t1') and find('t2'))
eq({ 'Show this diff once anyway', 'Type a path…', vim.fn.fnamemodify(tmp, ':~'), path('task'), 't1', 't2', 't3' }, labels())
answer('Show this diff once anyway')
eq(nil, asked)
assert(find('t1') and not find('Mixed'))
press('D')
tree('task')
assert(find('Mixed'))
answer(path('task'))
eq(' Local, 3 repos, saved', lines()[4])
press('D')
asked = nil
tree('task')
eq(nil, asked)
eq(' Local, 3 repos, saved', lines()[4])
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
eq(' Local, 3 repos, saved', lines()[4])
asked = nil
press('f')
answer('Forget the saved folder, follow the terminal')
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
answer('Forget the saved folder, follow the terminal')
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
eq({ ' ← Workspaces', ' ⇄ View: side by side  [s]', ' DIFF b', ' Local, vs main, saved' }, vim.list_slice(lines(), 1, 4))
asked = nil
press('f')
answer('Forget the saved folder, follow the terminal')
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
core.bin = tmp .. '/hc'
vim.env.T, vim.env.O = 'true', 'false'
eq('Command output is too large', exec_error(''))
vim.env.T, vim.env.O = 'false', 'true'
eq('Command timed out', exec_error(''))
core.bin = 'hc'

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
eq({ ' ← Workspaces', ' ⇄ View: side by side  [s]', ' DIFF b', ' Local, 2 repos', '', ' ▾ b  vs main', '   ? inner', '   ? x', ' ▾ inner  vs empty tree' }, vim.list_slice(lines(), 1, 9))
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

vim.fn.delete(tmp, 'rf')
print('ok')
