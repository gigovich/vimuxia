local api = vim.api
local herdr = require('vimuxia.herdr')
local M = {}
local attached = {}
local history_lines = 10000
-- Track visits, not just hidden buffers: the previous terminal can be in
-- another visible split. Newest last, so evicting an old entry is safe.
local recent = {}
local default_limit = 8
local max_hidden = default_limit

local function forget(address)
  for i = #recent, 1, -1 do
    if recent[i] == address then
      table.remove(recent, i)
      return
    end
  end
end

local function trim_cache()
  local hidden = 0
  for i = #recent, 1, -1 do
    local buf = attached[recent[i]]
    if not vim.fn.win_findbuf(buf)[1] then
      hidden = hidden + 1
      if hidden > max_hidden then api.nvim_buf_delete(buf, { force = true }) end
    end
  end
end

function M.set_cache_limit(limit)
  if limit == nil then limit = default_limit end
  assert(limit == false or (type(limit) == 'number' and limit > 0 and limit % 1 == 0),
    'vimuxia: max_hidden must be a positive integer or false for unlimited')
  max_hidden = limit or math.huge
  if #recent > max_hidden then vim.schedule(trim_cache) end
end

local function activate(address)
  if M.active == address then return end
  if address then
    forget(address)
    recent[#recent + 1] = address
  end
  M.active = address
  api.nvim_exec_autocmds('User', { pattern = 'VimuxiaActiveChanged' })
end

local function close(buf)
  local previous = vim.b[buf].vimuxia_previous
  local win = vim.fn.bufwinid(buf)
  if previous and win ~= -1 then
    if not api.nvim_buf_is_valid(previous) then previous = api.nvim_create_buf(true, false) end
    api.nvim_win_set_buf(win, previous)
  elseif win ~= -1 and vim.fn.winlayout()[1] ~= 'leaf' then
    api.nvim_win_close(win, true)
  end
  if api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, { force = true }) end
end

function M.content_window(sidebar)
  local function usable(win)
    return win ~= 0 and win ~= sidebar and api.nvim_win_get_config(win).relative == ''
      and not vim.wo[win].winfixbuf
  end
  if not sidebar and usable(api.nvim_get_current_win()) then return api.nvim_get_current_win() end
  local last = vim.fn.win_getid(vim.fn.winnr('#'))
  if usable(last) then return last end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if usable(win) then return win end
  end
end

local function display(sidebar, direction, title, buf)
  local win = M.content_window(sidebar)
  if not buf then
    buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = 'wipe'
    vim.keymap.set('n', 'q', function() close(buf) end,
      { buffer = buf, desc = 'Close Vimuxia buffer' })
  end
  if win and not direction then
    local current = api.nvim_win_get_buf(win)
    -- Switching terminals should still return to the original editor buffer.
    if vim.b[current].vimuxia_terminal then
      vim.b[buf].vimuxia_previous = vim.b[current].vimuxia_previous
    else
      vim.b[buf].vimuxia_previous = current
    end
    api.nvim_set_current_win(win)
    api.nvim_win_set_buf(win, buf)
  else
    vim.b[buf].vimuxia_previous = nil
    win = api.nvim_open_win(buf, true, { split = direction or 'right', win = win or sidebar })
  end
  local wo = vim.wo[win][0]
  -- A dynamic status column can shrink libvterm without a WinResized event.
  -- Keep the entire split available to the PTY, including on cached returns.
  wo.number, wo.relativenumber, wo.signcolumn = false, false, 'no'
  wo.foldcolumn, wo.statuscolumn = '0', ''
  wo.winbar = ' ' .. title:gsub('%%', '%%%%')
  return buf
end

-- Keep the image off disk on the client. Core accepts base64 and owns the
-- uploaded file for the lifetime of the destination terminal.
local clipboard_png = [[
ObjC.import('AppKit')
function run() {
  const board = $.NSPasteboard.generalPasteboard
  let png = board.dataForType($.NSPasteboardTypePNG)
  if (png.isNil()) {
    const tiff = board.dataForType($.NSPasteboardTypeTIFF)
    if (tiff.isNil()) return
    const bitmap = $.NSBitmapImageRep.imageRepWithData(tiff)
    png = bitmap.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $({}))
    if (png.isNil()) throw Error('Cannot convert clipboard image to PNG')
  }
  if (png.length > 8 * 1024 * 1024) throw Error('PNG exceeds the Herdr 8 MB limit')
  $.NSFileHandle.fileHandleWithStandardOutput.writeData(png.base64EncodedDataWithOptions(0))
}
]]

local function paste_image(address, buf, job)
  local function focused()
    return attached[address] == buf and api.nvim_get_current_buf() == buf and api.nvim_get_mode().mode == 't'
  end
  vim.system({ 'osascript', '-l', 'JavaScript', '-e', clipboard_png }, { timeout = 5000 }, vim.schedule_wrap(function(out)
    if not focused() then return end
    if out.code ~= 0 then
      vim.notify('Vimuxia: cannot read clipboard: ' .. vim.trim(out.stderr), vim.log.levels.ERROR)
    elseif out.stdout == '' then
      api.nvim_chan_send(job, '\022')
    else
      herdr.call('terminal.put', { terminal = address, name = 'clipboard.png', data = out.stdout }, function(result, err)
        if err then
          vim.notify('Vimuxia: ' .. err, vim.log.levels.ERROR)
        elseif focused() then
          api.nvim_put({ result.path }, 'c', false, true)
        end
      end)
    end
  end))
end

local function scrollback(buf)
  local opts = { buffer = buf }
  local up, down = '<ScrollWheelUp>', '<ScrollWheelDown>'
  local replay, resume = '<Plug>(VimuxiaWheelUp)', '<Plug>(VimuxiaWheelEnd)'
  local function over_terminal()
    return vim.fn.getmousepos().winid == api.nvim_get_current_win()
  end

  -- Let Nvim route the wheel to mouse-aware applications and other windows.
  -- Only a local scroll leaves Terminal mode. Nvim restores the live viewport
  -- on TermLeave, so apply the first upward step in Normal mode.
  vim.keymap.set('t', up, up .. replay, opts)
  vim.keymap.set('t', replay, '<Nop>', opts)
  vim.keymap.set('n', replay, function()
    return vim.fn.line('w0') > 1 and up or 'i'
  end, { buffer = buf, expr = true })

  -- Entering Terminal mode (including native "i") follows the live cursor.
  vim.keymap.set({ 'n', 't' }, down, down .. resume, opts)
  vim.keymap.set('t', resume, '<Nop>', opts)
  vim.keymap.set('n', resume, function()
    if over_terminal() and vim.fn.line('w$') == vim.fn.line('$') then vim.cmd.startinsert() end
  end, opts)

  -- Bypass application mouse tracking. macOS can turn Shift+wheel into
  -- horizontal wheel events before Ghostty sees them.
  local function force(key, direction)
    vim.keymap.set({ 'n', 't' }, key, function()
      if not over_terminal() then return key end
      if api.nvim_get_mode().mode == 't' then
        if direction == down or vim.fn.line('w0') == 1 then return '' end
        return [[<C-\><C-n>]] .. up
      end
      return direction == up and up or down .. resume
    end, { buffer = buf, expr = true })
  end
  force('<S-ScrollWheelUp>', up)
  force('<S-ScrollWheelDown>', down)
  if vim.fn.has('mac') == 1 then
    force('<S-ScrollWheelLeft>', up)
    force('<S-ScrollWheelRight>', down)
  end
end

local function resume(address, sidebar, direction)
  local existing = attached[address]
  local win = vim.fn.win_findbuf(existing)[1]
  if win then api.nvim_set_current_win(win) else display(sidebar, direction, 'Herdr / ' .. address, existing) end
  vim.cmd.startinsert()
end

function M.open(term, sidebar, direction)
  local address = term.address
  if attached[address] then return resume(address, sidebar, direction) end

  local buf = display(sidebar, direction, 'Herdr / ' .. address)
  -- Core's first paint restores the cursor and colors (?1049l) before erasing
  -- the screen. Seed libvterm's saved attributes on the viewer's PTY first.
  local cmd = { '/bin/sh', '-c', [[printf '\033[?1048h'; exec "$@"]], 'vimuxia',
    herdr.bin, 'attach', address, '--history', tostring(history_lines) }
  local ok, job = pcall(require('vimuxia.graphics').start, buf, term, cmd)
  if not ok or job <= 0 then
    close(buf)
    vim.notify('Vimuxia: cannot start ' .. cmd[1] .. ': ' .. tostring(job), vim.log.levels.ERROR)
    return
  end
  attached[address] = buf
  vim.bo[buf].bufhidden = 'hide'
  vim.b[buf].vimuxia_terminal = true
  if vim.bo[buf].scrollback < history_lines then vim.bo[buf].scrollback = history_lines end
  scrollback(buf)
  -- Vim's alternate buffer is window-local and may be a file. Use the
  -- previous live session across splits, preserving counted CTRL-^ commands.
  local previous = '<Plug>(VimuxiaPrevious)'
  vim.keymap.set('n', previous, function() resume(recent[#recent - 1]) end,
    { buffer = buf, desc = 'Switch to previous Vimuxia terminal' })
  local function switch_key()
    local typing = api.nvim_get_mode().mode == 't'
    if #recent < 2 or (not typing and vim.v.count > 0) then return '<C-^>' end
    return typing and [[<C-\><C-n>]] .. previous or previous
  end
  -- CSI-u terminals can report the digit separately from ASCII Ctrl-^.
  for _, key in ipairs({ '<C-^>', '<C-6>' }) do
    vim.keymap.set({ 'n', 't' }, key, switch_key,
      { buffer = buf, expr = true, desc = 'Switch to previous Vimuxia terminal' })
  end
  if vim.fn.has('mac') == 1 then
    vim.keymap.set('t', '<C-v>', function() paste_image(address, buf, job) end,
      { buffer = buf, desc = 'Paste clipboard image into Herdr terminal' })
  end
  -- Read the second key like Nvim's terminal prefix, independent of timeoutlen.
  -- Ctrl-M arrives as CR on legacy terminals or a distinct key with CSI-u.
  vim.keymap.set({ 'n', 't' }, [[<C-\>]], function()
    local key = vim.fn.getcharstr()
    if key == 'm' or key == '\r' or vim.fn.keytrans(key) == '<C-M>' then
      require('vimuxia').focus_active()
    else
      -- Replay native sequences such as Ctrl-\ Ctrl-N without remapping the prefix.
      api.nvim_feedkeys(vim.keycode([[<C-\>]]) .. key, 'ni', false)
    end
  end, { buffer = buf, desc = 'Ctrl-\\ m: open sidebar at the active terminal' })
  -- nowait keeps global <Esc><Esc> mappings from leaving Terminal mode.
  vim.keymap.set('t', '<Esc>', '<Esc>', { buffer = buf, nowait = true, desc = 'Send Escape to terminal' })
  api.nvim_create_autocmd('BufHidden', {
    buffer = buf,
    callback = function()
      -- Wait until the destination is visible before counting hidden PTYs.
      if #recent > max_hidden then vim.schedule(trim_cache) end
    end,
  })
  api.nvim_create_autocmd('BufEnter', {
    buffer = buf,
    callback = function()
      if attached[address] == buf then activate(address) end
    end,
  })
  api.nvim_create_autocmd({ 'TermClose', 'BufWipeout' }, {
    buffer = buf, once = true,
    callback = function(event)
      forget(address)
      attached[address] = nil
      if M.active == address then activate(nil) end
      if event.event == 'TermClose' and vim.v.event.status == 0 then
        vim.schedule(function()
          if api.nvim_buf_is_valid(buf) then close(buf) end
        end)
      end
    end,
  })
  activate(address)
  vim.cmd.startinsert()
end

function M.detach()
  if not vim.b.vimuxia_terminal then
    vim.notify('Vimuxia: not a Herdr terminal', vim.log.levels.WARN)
    return
  end
  close(api.nvim_get_current_buf())
end

function M.history(term, sidebar)
  local address, lines = term.address, 2000
  local buf = display(sidebar, 'below', 'Herdr / ' .. address .. ' / history')
  local graphics = require('vimuxia.graphics')
  local finish = graphics.hold_size(attached[address], buf)
  api.nvim_buf_set_lines(buf, 0, -1, false, { 'Loading history…' })
  vim.bo[buf].modifiable = false
  herdr.call('terminal.read', { terminal = address, lines = lines }, function(result, err)
    if not api.nvim_buf_is_valid(buf) then return end
    local text = result and result.text or err
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, '\n', { plain = true }))
    vim.bo[buf].modifiable = false
    local win = vim.fn.bufwinid(buf)
    if win ~= -1 then api.nvim_win_set_cursor(win, { api.nvim_buf_line_count(buf), 0 }) end
    if result and result.how == 'history' then
      local cmd = { herdr.bin, 'attach', address, '--observe', '--history', tostring(lines) }
      if graphics.history(buf, term, text, cmd, finish) then return end
    end
    if finish then finish() end
  end)
end

return M
