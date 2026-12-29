-- Run: nvim --clean --headless --cmd 'set rtp+=.' -l tests/focus.lua
local api = vim.api
local core = require('vimuxia.herdr')
local graphics = require('vimuxia.graphics')
local terminal = require('vimuxia.terminal')
local vimuxia = require('vimuxia')

local terminals = {
  one = { address = 'one', argv = { 'sh' }, labels = {}, turn = 0, cwd = '/one', foreground = { cwd = '/one' } },
  two = { address = 'two', argv = { 'sh' }, labels = {}, turn = 0, cwd = '/two', foreground = { cwd = '/two' } },
}
local spaces = {
  { id = 's1', name = 'alpha', folder = '/alpha',
    tabs = { { id = 't1', name = 'first', root = { content = { terminal = 'one' } } } } },
  { id = 's2', name = 'beta', folder = '/beta',
    tabs = { { id = 't2', name = 'second', root = { content = { terminal = 'two' } } } } },
}
core.subscribe = function(on_change, on_layout)
  on_change(terminals)
  vim.schedule(on_layout)
  return function() end
end
core.call = function(method, params, callback)
  vim.schedule(function()
    callback(method == 'machine.list' and { machines = {} } or { version = 1, value = { spaces = spaces } })
  end)
end

local real_start = graphics.start
graphics.start = function(buf, term, cmd)
  return real_start(buf, term, { 'sleep', '5' })
end

local editor = api.nvim_get_current_buf()
api.nvim_buf_set_lines(editor, 0, -1, false, { 'editor' })
terminal.open(terminals.one, nil)
vim.cmd('stopinsert')
local termwin = api.nvim_get_current_win()
local termbuf = api.nvim_get_current_buf()

local function lines(buf) return api.nvim_buf_get_lines(buf, 0, -1, false) end
local function find(buf, needle)
  for i, line in ipairs(lines(buf)) do
    if line:find(needle, 1, true) then return i end
  end
end
local function cursor_on(win, buf, needle)
  local at = find(buf, needle)
  return at and api.nvim_win_get_cursor(win)[1] == at
end
local function press(keys)
  -- Without !, feedkeys skips Terminal mode and runs the Normal mapping instead.
  api.nvim_feedkeys(vim.keycode(keys), 'xt!', false)
end

-- Enter Terminal mode and use the native exit before opening the sidebar.
local entered = false
api.nvim_create_autocmd('TermEnter', { buffer = termbuf, callback = function() entered = true end })
press([[i<C-\><C-n>]])
assert(entered and api.nvim_get_mode().mode == 'nt' and api.nvim_get_current_win() == termwin)

-- Closed sidebar: press the chord while typing in the terminal.
entered = false
press([[i<C-\>m]])
assert(entered)
local side = api.nvim_get_current_win()
assert(side ~= termwin)
local sidebuf = api.nvim_win_get_buf(side)
assert(vim.wait(5000, function() return cursor_on(side, sidebuf, 'first') end, 10),
  table.concat(lines(sidebuf), '\n'))
assert(api.nvim_get_mode().mode == 'n')

-- Visible sidebar: move away and collapse the host, then reveal must unfold it.
api.nvim_win_set_cursor(side, { 1, 0 })
api.nvim_set_current_win(termwin)
-- CSI-u preserves the modifier instead of sending a carriage return.
api.nvim_feedkeys(api.nvim_eval([["i\<C-\>\<*C-M>"]]), 'xt!', false)
assert(api.nvim_get_current_win() == side)
assert(vim.wait(5000, function() return cursor_on(side, sidebuf, 'first') end, 10))

local local_line = assert(find(sidebuf, 'Local'))
api.nvim_win_set_cursor(side, { local_line, 0 })
press('<CR>')
assert(not find(sidebuf, 'first'))
api.nvim_set_current_win(termwin)
assert(api.nvim_get_mode().mode == 'nt')
press([[<C-\>m]])
assert(api.nvim_get_current_win() == side)
assert(vim.wait(5000, function() return cursor_on(side, sidebuf, 'first') end, 10),
  table.concat(lines(sidebuf), '\n'))

-- Another active terminal: reveal unfolds its workspace and selects its tab.
local beta = assert(find(sidebuf, 'beta'))
api.nvim_win_set_cursor(side, { beta, 0 })
press('<CR>')
assert(not find(sidebuf, 'second'))
api.nvim_set_current_win(termwin)
terminal.active = 'two'
press([[<C-\><C-m>]])
assert(api.nvim_get_current_win() == side)
assert(vim.wait(5000, function() return cursor_on(side, sidebuf, 'second') end, 10),
  table.concat(lines(sidebuf), '\n'))

graphics.start = real_start
api.nvim_buf_delete(termbuf, { force = true })
print('focus: ok')
