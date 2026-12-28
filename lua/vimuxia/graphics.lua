local api = vim.api
local cache = require('vimuxia.image_cache')
local history = require('vimuxia.image_history')
local M = {}
local ns = api.nvim_create_namespace('vimuxia.graphics')
local owners = {}
local next_id = 0x1000000 -- outside the 24-bit IDs used by Unicode placeholders
local MAX_ENCODED = 16 * 1024 * 1024
-- Release the initial frame even when Core/hc framing changes or stalls.
M.loading_timeout = 15000
local detached, cached_bytes = {}, 0

local function apc(command)
  return '\27_G' .. command .. '\27\\'
end

local function remove(image, placement)
  local suffix = placement and (',p=' .. placement) or ''
  local mode = placement and 'i' or 'I'
  api.nvim_ui_send(apc(('a=d,d=%s,q=2,i=%d%s'):format(mode, image.id, suffix)))
end

local function clear(state, key, placement)
  local image = state.images[key]
  if not image then return end
  if image.id then remove(image, placement) end
  for id, loc in pairs(image.places) do
    if not placement or placement == id then
      api.nvim_buf_del_extmark(state.buf, ns, loc.mark)
      image.places[id] = nil
    end
  end
  if not placement then
    if image.id then owners[image.id] = nil end
    state.bytes = state.bytes - image.bytes
    state.images[key] = nil
  end
end

local function clear_all(state)
  for key in pairs(state.images) do clear(state, key) end
  state.pending = nil
end

-- OMP also paints individual horizontal bands. Anchor each at its terminal
-- buffer row, not at the outer TUI cursor (which may be in another split).
local function draw(state, image, id, loc, win)
  local pos = api.nvim_buf_get_extmark_by_id(state.buf, ns, loc.mark, { details = true })
  if not pos[1] or pos[3].invalid then return clear(state, image.key, id) end
  local at = win ~= -1 and vim.fn.screenpos(win, pos[1] + 1, 1) or nil
  local visible = at and at.row > 0 and loc.col + loc.cols <= api.nvim_win_get_width(win)
    and vim.fn.screenpos(win, pos[1] + loc.rows, 1).row == at.row + loc.rows - 1
  if not visible then
    if loc.screen then
      remove(image, id)
      loc.screen = nil
    end
    return
  end
  local screen = ('\27[%d;%dH'):format(at.row, at.col + loc.col)
  if loc.screen == screen then return end
  loc.screen = screen
  api.nvim_ui_send('\x1b7' .. screen .. apc(loc.command) .. '\x1b8')
end

local function redraw(state)
  if state.scheduled then return end
  state.scheduled = true
  vim.schedule(function()
    state.scheduled = false
    if not next(state.images) then return end
    local win = vim.fn.bufwinid(state.buf)
    for _, image in pairs(state.images) do
      for id, loc in pairs(image.places) do draw(state, image, id, loc, win) end
    end
  end)
end

-- Keep chunk streams from different PTYs separate until their first placement.
-- Only send validated inline PNG data. Never relay a child-supplied escape
-- sequence, file path, shared memory reference or global delete to the host.
local function upload(image, virtual)
  if image.id then return true end
  if virtual then
    -- The foreground RGB of OMP's U+10EEEE cells encodes this exact ID.
    if image.key > 0xffffff then return false end
    local owner = owners[image.key]
    if owner then
      if vim.fn.bufwinid(owner.buf) ~= -1 then return false end
      remove(owner)
      owner.id = nil
    end
    image.id = image.key
  else
    next_id = next_id + 1
    image.id = next_id
  end
  owners[image.id] = image
  local header = ('a=t,f=100,i=%d,'):format(image.id)
  for i, chunk in ipairs(image.chunks) do
    api.nvim_ui_send(apc(header .. (i == #image.chunks and 'q=2,m=0;' or 'q=2,m=1;') .. chunk))
    header = ''
  end
  if not virtual then image.chunks = nil end
  return true
end

local function place(state, image, cmd, cursor)
  local cols, rows = cmd.c, cmd.r
  if not cols or not rows or cols < 1 or rows < 1 or cols > 4096 or rows > 4096 then return end
  local virtual = cmd.U == 1
  if virtual and image.chunks and image.key <= 0xffffff then
    image.buf = state.buf
    local prior = image.virtual
    image.virtual = cmd
    if not prior or prior.c ~= cols or prior.r ~= rows then cache.save(state.scope, image) end
  end
  if not upload(image, virtual) then return end
  local id = cmd.p or 1
  if virtual then
    -- Neovim preserves the placeholder cells through scroll, clipping and
    -- reflow. libvterm does not preserve SGR 58, so use one default placement.
    api.nvim_ui_send(apc(('a=p,q=2,U=1,i=%d,p=1,c=%d,r=%d'):format(image.id, cols, rows)))
    return
  end
  local line = cursor[1] - 1
  if line < 0 or line >= api.nvim_buf_line_count(state.buf) then return end
  local prev = image.places[id]
  local mark = api.nvim_buf_set_extmark(state.buf, ns, line, 0, {
    id = prev and prev.mark, end_row = line + 1, end_col = 0, invalidate = true, right_gravity = false,
  })
  local command = ('a=p,q=2,i=%d,p=%d,c=%d,r=%d'):format(image.id, id, cols, rows)
  local crop = (',x=%d,y=%d,w=%d,h=%d'):format(cmd.x or 0, cmd.y or 0, cmd.w or 0, cmd.h or 0)
  image.places[id] = {
    mark = mark, col = cursor[2], cols = cols, rows = rows, screen = prev and prev.screen,
    command = command .. ',C=1' .. crop,
  }
  if prev and prev.command ~= image.places[id].command then
    remove(image, id)
    image.places[id].screen = nil
  end
  redraw(state)
end

local function request(state, data)
  local seq = data.sequence
  if seq:sub(1, 3) ~= '\27_G' then return end
  local header, payload = seq:match('^...([^;]*);?(.*)$')
  local cmd = {}
  for k, v in header:gmatch('(%a)=([^,]+)') do
    if k == 'a' or k == 'd' or k == 't' or k == 'e' then
      cmd[k] = v
    elseif v:match('^%d+$') and #v <= 10 then
      cmd[k] = tonumber(v)
    else
      state.pending = nil
      return
    end
  end
  local key = cmd.i
  if cmd.a == 'q' then
    if key and cmd.q ~= 2 and (not cmd.t or cmd.t == 'd') then
      local features = cmd.e == 'T' and ',e=T,U=1,C=1' or ''
      api.nvim_chan_send(state.job, apc(('i=%d%s;OK'):format(key, features)))
    end
    return
  end
  if cmd.a == 'd' then
    if cmd.d == 'I' or cmd.d == 'i' then
      clear(state, key, cmd.p)
      if cmd.d == 'I' and key and not cmd.p then cache.drop(state.scope, key) end
    elseif cmd.d == 'A' then
      clear_all(state)
      cache.drop(state.scope)
    end
    return
  end
  if cmd.a == 'p' then
    if state.images[key] then place(state, state.images[key], cmd, data.cursor) end
    return
  end
  local image = state.pending
  state.pending = nil
  if not image or cmd.a then
    if (cmd.a and cmd.a ~= 't' and cmd.a ~= 'T') or cmd.f ~= 100 or (cmd.t and cmd.t ~= 'd') then return end
    if not key and cmd.a ~= 'T' then return end
    image = { key = key or 0, cmd = cmd, cursor = data.cursor, bytes = 0, chunks = {}, places = {} }
  end
  if #payload == 0 or #payload > 4096 or payload:find('[^A-Za-z0-9+/=]') then return end
  if image.bytes == 0 and not vim.startswith(payload, 'iVBORw0KGgo') then return end
  image.bytes = image.bytes + #payload
  if image.bytes > MAX_ENCODED then return end
  image.chunks[#image.chunks + 1] = payload
  if cmd.m == 1 then state.pending = image; return end
  clear(state, image.key)
  while state.bytes + image.bytes > MAX_ENCODED do clear(state, (next(state.images))) end
  state.images[image.key] = image
  state.bytes = state.bytes + image.bytes
  if image.cmd.a == 'T' then place(state, image, image.cmd, image.cursor) end
end

-- Core restores placeholder cells on reattach, but not the PNG they refer to.
-- Retain only virtual placements, bounded across all detached terminals.
local function remember(state, address)
  local saved = { images = {}, bytes = 0 }
  for key, image in pairs(state.images) do
    if image.virtual and image.chunks then
      saved.images[key] = image
      saved.bytes = saved.bytes + image.bytes
    end
  end
  clear_all(state)
  if saved.bytes == 0 then return end
  while cached_bytes + saved.bytes > MAX_ENCODED do
    local victim = next(detached)
    cached_bytes = cached_bytes - detached[victim].bytes
    detached[victim] = nil
  end
  cached_bytes = cached_bytes + saved.bytes
  detached[address] = saved
end

-- Neovim 0.12's libvterm arms autowrap one cell early after CSI REP.
-- Leave the last two cells to ordinary text, so REP itself never ends in
-- the penultimate column, even when the run fills the entire row.
local function repeat_cells(data, previous)
  if not data:find('\27%[%d*b') then return data end
  return (data:gsub('()\27%[(%d*)b', function(at, digits)
    if #digits > 5 then return end
    local before = data:sub(math.max(1, at - 4), at - 1)
    if at <= 4 then before = previous .. before end
    local char = before:match('[ -~\194-\244][\128-\191]*$')
    if not char or vim.fn.strwidth(char) ~= 1 then return end
    local count = tonumber(digits) or 1
    if count <= 1 then return char end
    if count == 2 then return char .. char end
    return '\27[' .. (count - 2) .. 'b' .. char .. char
  end))
end

local function send(state, data)
  if state.tail then
    data = state.tail .. data
    state.tail = nil
  end
  -- Keep incomplete REP commands across PTY reads. Neovim also drops
  -- Kitty APC events if the last fragment contains just the terminator.
  local cut
  if state.graphics then
    cut = data:find('\27_G[^\27\7]*\27?$')
    if not cut and data:sub(-2) == '\27_' then cut = #data - 1 end
  end
  if not cut then
    cut = data:byte(-1) == 27 and #data or data:find('\27%[%d*$', -7)
  end
  if cut and #data - cut < 8192 then
    state.tail = data:sub(cut)
    data = data:sub(1, cut - 1)
  end
  if data == '' then return end
  -- The preceding UTF-8 character may itself straddle two reads.
  local previous = state.previous or ''
  state.previous = (#data < 4 and previous .. data or data):sub(-4)
  api.nvim_chan_send(state.channel, repeat_cells(data, previous))
end

local function restore(state, vt)
  local seen = {}
  history.each(vt, function(key)
    if seen[key] or state.images[key] then return end
    seen[key] = true
    local image = cache.load(state.scope, key, MAX_ENCODED)
    if not image or state.bytes + image.bytes > MAX_ENCODED then return end
    state.images[key] = image
    state.bytes = state.bytes + image.bytes
    place(state, image, image.virtual)
  end)
end

local function reveal(state)
  local pending = state.loading
  if not pending then return end
  state.loading = nil
  if state.load_timer then
    state.load_timer:stop()
    state.load_timer = nil
  end
  if state.closed then return end
  api.nvim_buf_del_extmark(state.buf, ns, pending.mark)
  if #pending > 0 then
    local data = #pending == 1 and pending[1] or table.concat(pending)
    if state.graphics then restore(state, data) end
    send(state, data)
  end
end

local function output(state, lines)
  if state.closed then return end
  for i, line in ipairs(lines) do
    if line:find('\n', 1, true) then lines[i] = line:gsub('\n', '\0') end
  end
  local data = #lines == 1 and lines[1] or table.concat(lines, '\n')
  local pending = state.loading
  if not pending then return send(state, data) end

  -- hc needs live replies to display queries before the first paint (CAN).
  -- Release the history and screen together so the complete placeholder
  -- colors are available before the first libvterm redraw.
  if #pending == 0 then
    local first = data:find('\24', 1, true)
    if not first then return send(state, data) end
    if first > 1 then
      send(state, data:sub(1, first - 1))
      data = data:sub(first)
    end
  end
  if history.append(pending, data) then reveal(state) end
end

local function supported()
  local term = vim.env.TERM or ''
  local kitty = vim.env.TERM_PROGRAM == 'ghostty' or term == 'xterm-ghostty' or term == 'xterm-kitty'
  return kitty and api.nvim_ui_send and vim.o.termguicolors and not vim.env.TMUX and not vim.env.ZELLIJ
end

-- Opening a history split resizes the live window. Don't let that resize
-- change the app's screen between terminal.read and the color snapshot.
local snapshots = {}
function M.hold_size(live, buf)
  if not live or not supported() or not cache.enabled() then return end
  local pending = snapshots[live] or { count = 0 }
  snapshots[live] = pending
  pending.count = pending.count + 1
  local function finish()
    if not pending then return end
    pending.count = pending.count - 1
    if pending.count == 0 then
      snapshots[live] = nil
      if pending.resize then vim.schedule(pending.resize) end
    end
    pending = nil
  end
  api.nvim_create_autocmd('BufWipeout', { buffer = buf, once = true, callback = finish })
  return finish
end

function M.history(buf, term, text, cmd, done)
  if not supported() or not cache.enabled() then return end
  local state = { buf = buf, scope = cache.scope(term), images = {}, bytes = 0 }
  -- A separate history window may coexist with the live terminal. Give its
  -- copies independent colors so closing one never deletes the other's PNG.
  local id = 0xffffff
  local started = history.observe(buf, text, cmd, done, function(key)
    local image = cache.load(state.scope, key, MAX_ENCODED)
    if not image or state.bytes + image.bytes > MAX_ENCODED then return end
    while owners[id] do id = id - 1 end
    image.key = id
    state.images[id] = image
    state.bytes = state.bytes + image.bytes
    place(state, image, image.virtual)
    return id
  end)
  if not started then return end
  api.nvim_create_autocmd({ 'BufWipeout', 'VimLeavePre' }, {
    buffer = buf, once = true, callback = function() clear_all(state) end,
  })
  return true
end

-- Match nvim_open_term's text grid, excluding the winbar and any gutter.
local function viewport(win)
  local info = vim.fn.getwininfo(win)[1]
  return math.max(1, info.width - info.textoff), info.height
end

function M.start(buf, term, cmd)
  local graphics = supported()
  local scope = graphics and cache.scope(term)
  local state = { buf = buf, graphics = graphics, scope = scope, images = {}, bytes = 0 }
  state.channel = api.nvim_open_term(buf, {
    force_crlf = false,
    on_input = function(_, _, _, data) api.nvim_chan_send(state.job, data) end,
  })
  state.loading = { mark = api.nvim_buf_set_extmark(buf, ns, 0, 0, {
    virt_text = { { '    Loading history…', 'Comment' } }, virt_text_pos = 'overlay',
  }) }
  local width, height = viewport(api.nvim_get_current_win())
  local job = vim.fn.jobstart(cmd, {
    pty = true, width = width, height = height,
    on_stdout = function(_, lines) output(state, lines) end,
    on_exit = function(_, status)
      if state.closed then return end
      state.exited = true
      reveal(state)
      if status ~= 0 then vim.notify('Vimuxia: hc attach exited ' .. status, vim.log.levels.ERROR) end
      vim.fn.chanclose(state.channel)
    end,
  })
  if job <= 0 then return job end
  state.job = job
  if M.loading_timeout and M.loading_timeout > 0 then
    state.load_timer = vim.defer_fn(function()
      state.load_timer = nil
      if state.closed or not state.loading then return end
      local buffered = #state.loading > 0
      reveal(state)
      if not state.exited then
        vim.notify(buffered
          and 'Vimuxia: hc attach sent an incomplete initial frame; continuing with the output received'
          or 'Vimuxia: hc attach did not send its initial frame; check that it is compatible with Vimuxia',
          vim.log.levels.WARN)
      end
    end, M.loading_timeout)
  end
  local saved = graphics and detached[scope]
  if saved then
    detached[scope] = nil
    cached_bytes = cached_bytes - saved.bytes
    state.images, state.bytes = saved.images, saved.bytes
    for _, image in pairs(state.images) do
      image.id = nil
      place(state, image, image.virtual)
    end
  end
  local group = api.nvim_create_augroup('VimuxiaGraphics' .. buf, {})
  if graphics then
    api.nvim_create_autocmd('TermRequest', {
      group = group, buffer = buf,
      callback = function(ev) request(state, ev.data) end,
    })
  end
  local function apply_size()
    if state.closed or state.exited then return end
    if snapshots[buf] then
      snapshots[buf].resize = apply_size
    else
      vim.fn.jobresize(job, width, height)
    end
  end
  local function resize()
    if next(state.images) then redraw(state) end
    local win = vim.fn.bufwinid(buf)
    if win == -1 then return end
    local cols, rows = viewport(win)
    if rows > 0 and (cols ~= width or rows ~= height) then
      width, height = cols, rows
      apply_size()
    end
  end
  api.nvim_create_autocmd({ 'WinResized', 'VimResized' }, { group = group, callback = resize })
  -- Restoring a cached terminal can change its viewport without resizing
  -- the window. Wait for the content window's winbar to be installed.
  api.nvim_create_autocmd('BufWinEnter', {
    group = group, buffer = buf,
    callback = function()
      for _, image in pairs(state.images) do
        if image.virtual and not image.id then place(state, image, image.virtual) end
      end
      vim.schedule(resize)
    end,
  })
  -- A split can resize and hide the terminal before WinResized fires.
  -- Its hidden grid keeps that last size and still receives live output.
  api.nvim_create_autocmd('BufWinLeave', { group = group, buffer = buf, callback = resize })
  api.nvim_create_autocmd({ 'WinScrolled', 'WinEnter', 'TabEnter', 'WinClosed' }, {
    group = group,
    callback = function() if next(state.images) then redraw(state) end end,
  })
  api.nvim_create_autocmd('VimLeavePre', { group = group, callback = function() clear_all(state) end })
  api.nvim_create_autocmd({ 'TermClose', 'BufWipeout' }, {
    group = group, buffer = buf, once = true,
    callback = function()
      state.closed = true
      reveal(state)
      if not state.exited then vim.fn.jobstop(job) end
      if graphics then remember(state, scope) end
      api.nvim_del_augroup_by_id(group)
    end,
  })
  return job
end

return M
