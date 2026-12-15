-- Run: nvim --clean --headless --cmd 'set rtp+=.' -l tests/diff.lua (needs hc and git)
local api = vim.api
vim.o.columns, vim.o.lines = 160, 40
local tmp = vim.uv.fs_realpath(vim.fn.tempname():match('.*/')) .. '/vimuxia-test'
vim.env.GIT_CONFIG_GLOBAL = '/dev/null'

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
mkdir many; (cd many; init a; echo x > x); (cd many; init b; echo x > x); git init -q many/b/inner
mkdir wide; for i in 1 2 3 4 5 6 7 8 9 10 11; do git init -q wide/$i; done
git init -q outer; mkdir outer/tasks; (cd outer/tasks; init c; echo x > x)
git init -q -b main mainline; (cd mainline; git commit -q --allow-empty -m1
  git update-ref refs/remotes/origin/main HEAD; echo x > unpushed; git add .; git commit -qm2)
git init -q empty; echo x > empty/x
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
  'broken', 'moved', 'bom' }) do
  workspace(name:gsub('/', '-'), tmp .. '/' .. name)
end
workspace('deep', tmp .. '/one/src/deep')
core.subscribe = function(on_change, on_layout)
  push = function() on_change(terminals) end
  vim.schedule(function() on_layout() push() end)
  return function() stopped = true end
end
core.call = function(method, _, callback)
  vim.schedule(function()
    callback(method == 'machine.list' and { machines = {} } or { version = 1, value = { spaces = spaces } })
  end)
end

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
local function body() return vim.list_slice(lines(), 4) end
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
eq({ ' DIFF one', ' Local, vs main', '', ' ▾ src/deep', '   M a.lua', ' M bin', ' M crlf',
  ' D del', ' ? end', ' ? sp é',
  ' A staged', ' ? tool.py', ' ? we ird' }, lines())
eq(40, api.nvim_win_get_width(side))
eq(5, api.nvim_win_get_cursor(side)[1])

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
press('D')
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
assert(find('11 repos') and find('Too many'))
press('D')
tree('nosuch')
assert(find('Folder not found'))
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

local exec = core.exec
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
vim.fn.delete(tmp, 'rf')
print('ok')
