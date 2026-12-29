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

-- Setting a buffer in a different window can fire BufEnter there even though
-- the user is still in the sidebar. Only a real visit belongs in Ctrl-6 history.
local swapping
local function swap(win, buf)
  swapping = buf
  local ok, err = pcall(api.nvim_win_set_buf, win, buf)
  swapping = nil
  if not ok then error(err) end
end

local function display(sidebar, direction, title, buf, preview)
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
    if preview then
      if preview.win ~= win or preview.buf ~= current then preview.previous = current end
      swap(win, buf)
    else
      api.nvim_set_current_win(win)
      api.nvim_win_set_buf(win, buf)
    end
  else
    vim.b[buf].vimuxia_previous = nil
    win = api.nvim_open_win(buf, not preview, { split = direction or 'right', win = win or sidebar })
    if preview then preview.previous = nil end
  end
  if preview then preview.win, preview.buf = win, buf end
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

-- A PTY includes every unused row below its prompt. While the sidebar has
-- focus, show more scrollback instead. For short sessions pad above line 1.
local preview_ns = api.nvim_create_namespace('vimuxia.preview')
local following

local function align_preview()
  local state = following
  if not state then return end
  state.pending = false
  local win, buf = state.win, state.buf
  if not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= buf then return end
  api.nvim_win_call(win, function()
    local last = vim.fn.prevnonblank(api.nvim_buf_line_count(buf))
    if last == 0 then return end
    -- Match the PTY height, excluding the winbar.
    local height = vim.fn.getwininfo(win)[1].height
    local pad = math.max(0, height - last)
    if pad ~= state.pad then
      if pad == 0 then
        api.nvim_buf_clear_namespace(buf, preview_ns, 0, -1)
      else
        local blanks = {}
        for i = 1, pad do blanks[i] = { { '' } } end
        api.nvim_buf_set_extmark(buf, preview_ns, 0, 0, {
          id = 1, virt_lines = blanks, virt_lines_above = true,
        })
      end
      state.pad = pad
    end
    -- Keep the cursor inside the viewport so 'scrolloff' can't expose blank rows.
    vim.fn.winrestview({
      topline = math.max(1, last - height + 1), topfill = pad,
      lnum = math.max(1, last - math.floor(height / 2)), col = 0,
    })
  end)
end

local function output_changed(_, buf)
  if not following or following.buf ~= buf or following.pending then return end
  -- Terminal refresh can append thousands of lines under textlock.
  following.pending = true
  vim.schedule(align_preview)
end

function M.stop_preview()
  local state = following
  following = nil
  if not state or not api.nvim_buf_is_valid(state.buf) then return end
  if state.pad > 0 then api.nvim_buf_clear_namespace(state.buf, preview_ns, 0, -1) end
  if api.nvim_win_is_valid(state.win) and api.nvim_win_get_buf(state.win) == state.buf then
    api.nvim_win_set_cursor(state.win, { api.nvim_buf_line_count(state.buf), 0 })
  end
end

local function attach(term, sidebar, direction, preview)
  local address = term.address
  local buf = display(sidebar, direction, 'Herdr / ' .. address, nil, preview)
  -- Core's first paint restores the cursor and colors (?1049l) before erasing
  -- the screen. Seed libvterm's saved attributes on the viewer's PTY first.
  local cmd = { '/bin/sh', '-c', [[printf '\033[?1048h'; exec "$@"]], 'vimuxia',
    herdr.bin, 'attach', address, '--history', tostring(history_lines) }
  local function start()
    return require('vimuxia.graphics').start(buf, term, cmd)
  end
  -- The PTY must use the content window's dimensions, not the sidebar's.
  local ok, job
  if preview then
    ok, job = pcall(api.nvim_win_call, preview.win, start)
  else
    ok, job = pcall(start)
  end
  if not ok or job <= 0 then
    close(buf)
    vim.notify('Vimuxia: cannot start ' .. cmd[1] .. ': ' .. tostring(job), vim.log.levels.ERROR)
    return
  end
  attached[address] = buf
  api.nvim_buf_attach(buf, false, { on_lines = output_changed })
  -- A preview that was never entered is wiped on the next selection.
  if not preview then vim.bo[buf].bufhidden = 'hide' end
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
      if attached[address] == buf and swapping ~= buf then
        vim.bo[buf].bufhidden = 'hide'
        activate(address)
      end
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
  if not preview then
    activate(address)
    vim.cmd.startinsert()
  end
end

function M.open(term, sidebar, direction)
  if attached[term.address] then return resume(term.address, sidebar, direction) end
  attach(term, sidebar, direction)
end

function M.preview(term, sidebar, preview)
  M.stop_preview()
  local buf = attached[term.address]
  local win = buf and vim.fn.bufwinid(buf)
  if not buf then
    attach(term, sidebar, nil, preview)
    buf = attached[term.address]
    if not buf then return end
    win = preview.win
  elseif win == -1 then
    display(sidebar, nil, 'Herdr / ' .. term.address, buf, preview)
    win = preview.win
  end
  following = { win = win, buf = buf, pad = 0 }
  align_preview()
end

-- A vertical split should go beside the original content, not a copy of its preview.
function M.restore_preview(preview)
  M.stop_preview()
  local win = preview.win
  if not win or not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= preview.buf then return end
  if preview.previous and api.nvim_buf_is_valid(preview.previous) then
    swap(win, preview.previous)
  elseif not preview.previous then
    api.nvim_win_close(win, true)
  end
  preview.win, preview.buf, preview.previous = nil, nil, nil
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
