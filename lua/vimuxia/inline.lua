local api = vim.api
local ns = api.nvim_create_namespace('vimuxia.inline')
local foldexpr = "v:lua.require'vimuxia.inline'.fold()"
-- Per buffer, the lines in or near a change. All other lines are folded.
local visible = {}
local M = {}

function M.fold()
  local lines = visible[api.nvim_get_current_buf()]
  return lines and not lines[vim.v.lnum] and 1 or 0
end

local function join(lines)
  if #lines == 1 and lines[1] == '' then return '' end
  return table.concat(lines, '\n') .. '\n'
end

-- Returns the lines of the change at a line of one side: first, last, and whether they are old.
-- A side without lines in the change gives the lines of the other side.
function M.change_at(base, current, line, old)
  for _, hunk in ipairs(vim.text.diff(join(base), join(current), { result_type = 'indices' })) do
    local start, count = unpack(hunk, old and 1 or 3)
    local from = math.max(start, 1)
    if line >= from and line < from + math.max(count, 1) then
      if count == 0 then
        old = not old
        start, count = unpack(hunk, old and 1 or 3)
      end
      return start, start + count - 1, old
    end
  end
end

-- Marks new lines and shows old ones as virtual lines. Returns the line of each change.
local function decorate(buf, base)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local changes, near = {}, {}
  -- Same context as the side-by-side view.
  local context = tonumber(vim.o.diffopt:match('context:(%d+)')) or 6
  local current = join(api.nvim_buf_get_lines(buf, 0, -1, false))
  local hunks = vim.text.diff(join(base), current, { result_type = 'indices' })
  for i, hunk in ipairs(hunks) do
    local old, old_count, new, new_count = unpack(hunk)
    local old_lines = {}
    for line = old, old + old_count - 1 do
      old_lines[#old_lines + 1] = { { base[line] .. (' '):rep(vim.o.columns), 'DiffDelete' } }
    end
    -- Without new lines, "new" is the line before the deleted ones.
    local above = new_count > 0 or new == 0
    changes[i] = { line = math.max(new, 1), above = above and #old_lines or 0 }
    for line = changes[i].line - context, new + new_count - 1 + context do near[line] = true end
    if old_count > 0 then
      api.nvim_buf_set_extmark(buf, ns, changes[i].line - 1, 0, {
        virt_lines = old_lines, virt_lines_above = above, virt_lines_overflow = 'scroll',
      })
    end
    if new_count > 0 then
      api.nvim_buf_set_extmark(buf, ns, new - 1, 0, { end_row = new + new_count - 2, line_hl_group = 'DiffAdd' })
    end
  end
  visible[buf] = near
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local wo = vim.wo[win][0]
    -- Setting the method again updates the folds and keeps the ones the user has opened.
    if wo.foldexpr == foldexpr then wo.foldmethod = 'expr' end
  end
  return changes
end

-- Adds mappings, for Normal mode by default, to a buffer that may be the user's file. Existing
-- buffer mappings win. Returns a function that removes the added ones.
function M.map(buf, maps)
  local added = {}
  api.nvim_buf_call(buf, function()
    for key, map in pairs(maps) do
      for _, mode in ipairs(map[3] or { 'n' }) do
        if vim.fn.maparg(key, mode, false, true).buffer ~= 1 then
          -- LazyVim has longer mappings that start with ga.
          vim.keymap.set(mode, key, map[2], { buffer = buf, desc = map[1], nowait = true })
          added[#added + 1] = { mode, key, map[2] }
        end
      end
    end
  end)
  return function()
    if not api.nvim_buf_is_valid(buf) then return end
    api.nvim_buf_call(buf, function()
      for _, map in ipairs(added) do
        local mode, key, action = unpack(map)
        -- Another plugin may have replaced or removed the mapping.
        if vim.fn.maparg(key, mode, false, true).callback == action then vim.keymap.del(mode, key, { buffer = buf }) end
      end
    end)
  end
end

-- Shows the diff against base in one window. Returns a function that removes it.
function M.show(win, buf, base)
  local changes = decorate(buf, base)
  local wo = vim.wo[win][0]
  wo.foldexpr, wo.foldmethod, wo.foldlevel, wo.foldenable = foldexpr, 'expr', 0, true
  local function go(change)
    api.nvim_win_set_cursor(0, { change.line, 0 })
    vim.cmd('normal! zz')
    -- Nvim hides virtual lines above the first line unless asked to show them.
    if vim.fn.line('w0') == 1 and changes[1].line == 1 then vim.fn.winrestview({ topfill = changes[1].above }) end
  end
  if changes[1] then api.nvim_win_call(win, function() go(changes[1]) end) end

  local unmap = M.map(buf, {
    [']c'] = { 'Next change', function()
      local line = api.nvim_win_get_cursor(0)[1]
      for _, change in ipairs(changes) do if change.line > line then return go(change) end end
    end },
    ['[c'] = { 'Previous change', function()
      local line = api.nvim_win_get_cursor(0)[1]
      for k = #changes, 1, -1 do if changes[k].line < line then return go(changes[k]) end end
    end },
  })
  local update = api.nvim_create_autocmd({ 'TextChanged', 'InsertLeave', 'FileChangedShellPost' }, {
    buffer = buf,
    callback = function() changes = decorate(buf, base) end,
  })
  return function()
    visible[buf] = nil
    if not api.nvim_buf_is_valid(buf) then return end
    api.nvim_del_autocmd(update)
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    unmap()
  end
end

-- A deleted file has no new lines to attach virtual ones to, so its old text is shown.
function M.show_deleted(buf)
  api.nvim_buf_set_extmark(buf, ns, 0, 0, { end_row = api.nvim_buf_line_count(buf) - 1, line_hl_group = 'DiffDelete' })
end

return M
