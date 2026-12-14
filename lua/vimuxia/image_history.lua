local api = vim.api
local M = {}
local cell = vim.fn.nr2char(0x10eeee)
local ns = api.nvim_create_namespace('vimuxia.history.images')

-- Core resets tab stops after the scrollback, paints the visible rows, then
-- restores the cursor. A pause in the PTY stream is not a frame boundary.
function M.append(frame, data)
  frame[#frame + 1] = data
  if frame.tail then data = frame.tail .. data end
  local start = 1
  if not frame.screen then
    local _, last = data:find('\27[3g', 1, true)
    if not last then
      frame.tail = data:sub(-3):match('(\27[^\27]*)$')
      return
    end
    frame.screen = true
    start = last + 1
  end
  if data:find('\27%[%d+;%d+H', start) then return true end
  frame.tail = data:sub(-16):match('(\27[^\27]*)$')
end

-- Kitty Unicode placeholders encode the low 24 bits of the image ID in the
-- foreground RGB. The history formatter emits SGR but never the PNG upload.
function M.each(vt, visit)
  if not vt:find(cell, 1, true) then return end
  local id
  for sgr, run in vt:gmatch('\27%[([%d;:]*)m([^\27]*)') do
    local r, g, b = sgr:match('38[;:]2[;:]:?(%d+)[;:](%d+)[;:](%d+)')
    if r then
      id = tonumber(r) * 65536 + tonumber(g) * 256 + tonumber(b)
    elseif sgr == '' or sgr == '0' or sgr == '39' then
      id = nil
    end
    if id and id <= 0xffffff and run:find(cell, 1, true) then visit(id, run) end
  end
end

-- terminal.read is plain text. For the separate history buffer recover just
-- the missing colors, never executing the observer's stream as terminal input.
local function colorize(buf, text, vt, color_for)
  local ids = {}
  M.each(vt, function(id, run)
    for _ in run:gmatch(cell) do ids[#ids + 1] = id end
  end)
  -- The terminal could have scrolled between the two snapshots.
  if #ids == 0 or #ids ~= select(2, text:gsub(cell, '')) then return end
  local groups, index, row = {}, 0, 0
  for line in (text .. '\n'):gmatch('([^\n]*)\n') do
    for at in line:gmatch('()' .. cell) do
      index = index + 1
      local id = ids[index]
      if groups[id] == nil then
        local rgb = color_for(id)
        if rgb then
          local group = ('VimuxiaImage%06x'):format(rgb)
          api.nvim_set_hl(0, group, { fg = rgb })
          groups[id] = group
        else
          groups[id] = false
        end
      end
      if groups[id] then
        api.nvim_buf_set_extmark(buf, ns, row, at - 1, { end_col = at - 1 + #cell, hl_group = groups[id] })
      end
    end
    row = row + 1
  end
end

function M.observe(buf, text, cmd, done, color_for)
  if not text:find(cell, 1, true) then return end
  local frame, timer = {}, nil
  local job = vim.fn.jobstart(cmd, {
    stdin = 'null',
    on_stdout = function(channel, lines)
      if not frame then return end
      if M.append(frame, table.concat(lines, '\n')) then
        local vt = table.concat(frame)
        frame = nil
        vim.fn.jobstop(channel)
        if api.nvim_buf_is_valid(buf) then colorize(buf, text, vt, color_for) end
      end
    end,
    on_exit = function()
      if timer and not timer:is_closing() then timer:close() end
      frame = nil
      if done then done() end
    end,
  })
  if job <= 0 then return end
  local function stop()
    if frame then
      frame = nil
      vim.fn.jobstop(job)
    end
  end
  timer = vim.defer_fn(stop, 15000)
  api.nvim_create_autocmd('BufWipeout', { buffer = buf, once = true, callback = stop })
  return true
end

return M
