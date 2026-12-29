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
local machines = {}
core.call = function(method, params, callback)
  vim.schedule(function()
    callback(method == 'machine.list' and { machines = machines } or { version = 1, value = { spaces = spaces } })
  end)
end

local real_start = graphics.start
graphics.start = function(buf, term, cmd)
  return real_start(buf, term, { '/bin/sh', '-c', [[
    printf '\030'
    seq 1 150
    printf '\033[3g\033[2J\033[4;1Hlive %s\033[1;1H' "$1"
    exec sleep 10
  ]], 'viewer', term.address })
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

-- The header and spacer don't count. No setup call is required.
press('3')
assert(cursor_on(side, sidebuf, 'first'))

for i = 3, 10 do
  local id = 'term' .. i
  terminals[id] = { address = id, argv = { 'sh' }, labels = {}, turn = 0 }
  spaces[i] = { id = 's' .. i, name = 'workspace' .. i,
    tabs = { { id = 't' .. i, name = 'tab' .. i, root = { content = { terminal = id } } } } }
end
terminals.term5.status = { state = 'working' }
machines[1] = { name = 'remote', state = 'unreachable' }
vimuxia.setup({ number_timeout_ms = 100 })
vimuxia.open()
side, sidebuf = api.nvim_get_current_win(), api.nvim_get_current_buf()
local function on(needle)
  return api.nvim_get_current_win() == side and cursor_on(side, sidebuf, needle)
end
assert(vim.wait(500, function() return find(sidebuf, 'tab10') and find(sidebuf, 'remote') end, 5))
local function right_label(needle)
  local line = assert(find(sidebuf, needle)) - 1
  local marks = api.nvim_buf_get_extmarks(sidebuf, -1, { line, 0 }, { line, -1 }, { details = true })
  for _, mark in ipairs(marks) do
    local details = mark[4]
    if details.virt_text_pos == 'right_align' then
      local label = ''
      for _, chunk in ipairs(details.virt_text) do label = label .. chunk[1] end
      return vim.trim(label)
    end
  end
end
assert(not right_label('VIMUXIA'))
assert(right_label('Local') == '1' and right_label('alpha') == '2' and right_label('first') == '3')
assert(right_label('tab5') == '11 󰦖' and right_label('remote') == '22')
local function jump(keys, needle)
  press(keys)
  assert(on(needle), 'expected ' .. needle .. ', got ' .. api.nvim_get_current_line())
end

-- Every digit moves immediately. A second digit extends the first jump.
jump('1', 'Local')
jump('1', 'tab5')
jump('10', 'workspace5')
jump('22', 'remote')
jump('1', 'Local')
vim.wait(120)
jump('2', 'alpha')
jump('<Esc>3', 'first')

-- Rebuild the sequence after folding. Enter consumes the current prefix.
jump('2<CR>', '  alpha')
assert(not find(sidebuf, 'first'))
jump('3', 'beta')
jump('4', 'second')
jump('21', 'remote')
jump('2<CR>', '  alpha')

-- Returning to the sidebar starts a fresh number.
jump('1', 'Local')
api.nvim_set_current_win(termwin)
api.nvim_set_current_win(side)
jump('2', 'alpha')
press([[<Esc>3<CR><C-\><C-n>]])
assert(api.nvim_get_current_win() == termwin and api.nvim_get_current_buf() == termbuf)

-- Selection shows live output without visiting the terminal. Enter reuses
-- the preview, and the previous-terminal shortcut skips unvisited previews.
press([[i<C-\>m]])
local entered_buf
api.nvim_create_autocmd('TermEnter', { callback = function(event) entered_buf = event.buf end })
local function previewed(address)
  assert(vim.wait(1000, function()
    local last = find(api.nvim_win_get_buf(termwin), 'live ' .. address)
    if not last then return false end
    local info = vim.fn.getwininfo(termwin)[1]
    return last > info.height and info.topline + info.height - 1 == last
  end, 5), table.concat(lines(api.nvim_win_get_buf(termwin)), '\n'))
  assert(api.nvim_get_current_win() == side and api.nvim_get_mode().mode == 'n' and not entered_buf)
  return api.nvim_win_get_buf(termwin)
end
press('7')
local transient = previewed('term3')
assert(terminal.active == 'one')
press('kk')
api.nvim_exec_autocmds('CursorMoved', { buffer = sidebuf })
local second = previewed('two')
assert(not api.nvim_buf_is_valid(transient) and terminal.active == 'one')
press([[<CR><C-\><C-n>]])
assert(entered_buf == second and api.nvim_get_current_win() == termwin and terminal.active == 'two')
press([[i<C-6><C-\><C-n>]])
assert(api.nvim_get_current_buf() == termbuf and terminal.active == 'one')
press([[i<C-\>m]])
entered_buf = nil
press('5')
assert(previewed('two') == second and terminal.active == 'one')
-- A previously scrolled viewer must return to live output on reselection.
api.nvim_win_set_cursor(termwin, { 1, 0 })
press('3')
assert(previewed('one') == termbuf)
press('5')
assert(previewed('two') == second)
press([[<CR><C-\><C-n>]])
assert(entered_buf == second and terminal.active == 'two')

vimuxia.setup({ numbers = false })
vimuxia.open()
side, sidebuf = api.nvim_get_current_win(), api.nvim_get_current_buf()
assert(vim.wait(500, function() return find(sidebuf, 'first') end, 5))
assert(not right_label('alpha') and right_label('tab5') == '󰦖')
-- Disabling numbers restores Normal-mode counts.
api.nvim_win_set_cursor(side, { 1, 0 })
press('2j')
assert(api.nvim_win_get_cursor(side)[1] == 3)
vimuxia.toggle()

graphics.start = real_start
api.nvim_buf_delete(termbuf, { force = true })
print('focus: ok')
