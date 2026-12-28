local api = vim.api
local core = require('vimuxia.herdr')
local ns = api.nvim_create_namespace('vimuxia.annotations')
local header = '^# (/.*)$'
local stores = {}
local editor
local M = {}

local function notify(text, level) vim.notify('Vimuxia: ' .. text, vim.log.levels[level or 'INFO']) end

-- Annotations of one diff, by target: a path with optional lines, as in the headers.
function M.get(machine, root)
  local key = machine .. ':' .. root
  stores[key] = stores[key] or { key = key, items = {} }
  return stores[key]
end

-- Drop the tree callback and forget empty stores after leaving or closing a diff.
function M.detach(notes)
  if not notes then return end
  notes.on_change = nil
  if notes.key and not next(notes.items) then stores[notes.key] = nil end
end

function M.target(path, first, last, old)
  path = path:gsub('%c', ' ')
  if not first then return path end
  return ('%s[%s%d%s]'):format(path, old and 'old ' or '', first, last > first and '-' .. last or '')
end

function M.parse_target(target)
  local path, old, first, last = target:match('^(.*)%[(o?l?d? ?)(%d+)%-?(%d*)%]$')
  if not path then return { path = target } end
  first = tonumber(first)
  return { path = path, first = first, last = tonumber(last) or first, old = old ~= '' }
end

function M.counts(notes)
  local total, by_path = 0, {}
  for target in pairs(notes and notes.items or {}) do
    local path = M.parse_target(target).path
    total, by_path[path] = total + 1, (by_path[path] or 0) + 1
  end
  return total, by_path
end

function M.clean(text)
  text = text:gsub('^%s*\n', ''):gsub('%s+$', '')
  return (('\n' .. text):gsub('\n# /', '\n # /'):sub(2))
end

function M.sorted(items)
  local targets = vim.tbl_keys(items)
  table.sort(targets, function(a, b)
    local x, y = M.parse_target(a), M.parse_target(b)
    if x.path ~= y.path then return x.path < y.path end
    if x.first ~= y.first then return (x.first or 0) < (y.first or 0) end
    return a < b
  end)
  return targets
end

function M.render(notes)
  return table.concat(vim.tbl_map(function(target)
    return '# ' .. target .. '\n' .. notes.items[target] .. '\n'
  end, M.sorted(notes.items)), '\n')
end

-- Comments of a pull request go to the agent together with the annotations.
local function render_all(notes)
  local own, comments = M.render(notes), notes.comments and M.render(notes.comments) or ''
  return own .. (own ~= '' and comments ~= '' and '\n' or '') .. comments
end

local function parse(lines)
  local blocks, items, target = {}, {}, nil
  for _, line in ipairs(lines) do
    local found = line:match(header)
    if found then
      target = vim.trim(found)
      blocks[target] = blocks[target] or {}
    elseif target then
      table.insert(blocks[target], line)
    elseif vim.trim(line) ~= '' then
      return nil, 'text before the first "# /path" line: ' .. line
    end
  end
  for name, block in pairs(blocks) do
    local text = M.clean(table.concat(block, '\n'))
    if text ~= '' then items[name] = text end
  end
  return items
end

local function update(notes, items)
  if vim.deep_equal(items, notes.items) then return end
  notes.items, notes.dirty = items, next(items) ~= nil
  if notes.on_change then notes.on_change() end
end

-- Removes published annotations, but keeps those that changed since then.
function M.remove(notes, published)
  local items = {}
  for target, text in pairs(notes.items) do
    if published[target] ~= text then items[target] = text end
  end
  update(notes, items)
end

-- Unsaved text stops any action that would lose or ignore it.
function M.close_editor()
  if not editor or not api.nvim_win_is_valid(editor.win) then return true end
  if vim.bo[editor.buf].modified then
    api.nvim_set_current_win(editor.win)
    notify('save or close this annotation first', 'WARN')
    return false
  end
  api.nvim_win_close(editor.win, true)
  return true
end

local function open_editor(title, text, height, save)
  if not M.close_editor() then return end
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_name(buf, 'vimuxia://annotations/' .. buf)
  -- Undo must not remove the initial text.
  vim.bo[buf].undolevels = -1
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, '\n', { plain = true }))
  vim.bo[buf].undolevels = vim.go.undolevels
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].modified = 'acwrite', 'wipe', false
  vim.b[buf].autoformat = false
  local width = math.max(1, math.min(100, vim.o.columns - 4))
  height = math.max(1, math.min(height, vim.o.lines - 4))
  local win = api.nvim_open_win(buf, true, {
    relative = 'editor', style = 'minimal', border = 'rounded', width = width, height = height,
    row = math.max(0, math.floor((vim.o.lines - height - 2) / 2)),
    col = math.max(0, math.floor((vim.o.columns - width - 2) / 2)),
    title = ' ' .. title .. ' ', title_pos = 'center',
    footer = ' Ctrl-S  save and close · q  close ', footer_pos = 'right',
  })
  editor = { buf = buf, win = win }
  vim.bo[buf].filetype = 'markdown'
  -- Markdown would hide the brackets around line numbers.
  vim.wo[win][0].wrap, vim.wo[win][0].conceallevel = true, 0
  vim.wo[win].winfixbuf = true
  api.nvim_create_autocmd('BufWriteCmd', {
    buffer = buf,
    callback = function()
      local err = save(api.nvim_buf_get_lines(buf, 0, -1, false))
      if err then return notify(err, 'WARN') end
      vim.bo[buf].modified = false
    end,
  })
  vim.keymap.set('i', '<C-s>', '<Esc><C-s>', { buffer = buf, remap = true, desc = 'Save and close' })
  vim.keymap.set({ 'n', 'x' }, '<C-s>', function()
    vim.cmd.write()
    if not vim.bo[buf].modified then api.nvim_win_close(win, true) end
  end, { buffer = buf, desc = 'Save and close' })
  vim.keymap.set('n', 'q', '<cmd>confirm quit<CR>', { buffer = buf, desc = 'Close' })
  if text == '' then vim.cmd.startinsert() end
end

function M.edit(notes, target)
  local text = notes.items[target] or ''
  open_editor(vim.fs.basename(target), text, 8, function(lines)
    local items = vim.deepcopy(notes.items)
    local new = M.clean(table.concat(lines, '\n'))
    items[target] = new ~= '' and new or nil
    update(notes, items)
  end)
end

-- The annotations that cover the line.
function M.at_line(notes, path, line, old)
  local items = {}
  for target, text in pairs(notes.items) do
    local at = M.parse_target(target)
    if at.path == M.target(path) and at.first and at.old == old and at.first <= line and line <= at.last then
      items[target] = text
    end
  end
  return items
end

-- Edits the closest annotation that covers the line, or adds one for the line.
function M.edit_line(notes, path, line, old)
  local found, size = M.target(path, line, line, old), math.huge
  for target in pairs(notes.items[found] and {} or M.at_line(notes, path, line, old)) do
    local at = M.parse_target(target)
    if at.last - at.first < size then found, size = target, at.last - at.first end
  end
  M.edit(notes, found)
end

local function ready(notes, render)
  if not M.close_editor() then return false end
  if notes and render(notes) ~= '' then return true end
  notify('no annotations yet; press a on a file, or ga in its diff')
end

function M.edit_all(notes)
  if not ready(notes, M.render) then return end
  open_editor('Annotations', vim.trim(M.render(notes)), math.floor(vim.o.lines * 0.8), function(lines)
    local items, err = parse(lines)
    if err then return err end
    update(notes, items)
  end)
end

function M.copy(notes)
  if not ready(notes, render_all) then return end
  vim.fn.setreg('"', render_all(notes))
  -- A clipboard tool that fails only prints a message.
  if vim.fn.has('clipboard') == 1
    and api.nvim_exec2([[call setreg('+', getreg('"'))]], { output = true }).output == '' then
    notify('annotations copied to the clipboard')
  else
    notify('no working clipboard tool; annotations are in the unnamed register, paste them with p', 'WARN')
  end
  notes.dirty = false
end

function M.send(notes, agents)
  if not ready(notes, render_all) then return end
  if #agents == 0 then return notify('no running agents on this machine') end
  require('vimuxia.select').select(agents, {
    prompt = 'Send annotations to:',
    format_item = function(agent) return agent.label end,
  }, function(agent)
    if not agent then return end
    local items = notes.items
    notify('sending annotations to ' .. agent.label)
    core.send(agent.address, render_all(notes), function(err)
      if err then return notify('cannot send annotations: ' .. err, 'ERROR') end
      if notes.items == items then notes.dirty = false end
      notify('annotations sent to ' .. agent.label)
    end)
  end)
end

-- Ends the review. Returns false when the user wants to stay.
function M.leave(notes)
  if not M.close_editor() then return false end
  -- A running submission removes the annotations itself, and a failed one must not lose them.
  if not notes or notes.submitting then return true end
  if notes.dirty then
    local prompt = ('Annotations that are not copied: %d. They will be lost.'):format(M.counts(notes))
    local choice = vim.fn.confirm(prompt, '&Copy and leave\n&Leave without copying\n&Stay', 1, 'Warning')
    if choice == 1 then M.copy(notes) elseif choice ~= 2 then return false end
  end
  notes.items, notes.dirty = {}, false
  M.detach(notes)
  return true
end

function M.clear(buf)
  if api.nvim_buf_is_valid(buf) then api.nvim_buf_clear_namespace(buf, ns, 0, -1) end
end

local function add_marks(items, buf, path, old, sign, hl, hint)
  for target, text in pairs(items) do
    local at = M.parse_target(target)
    if at.path == M.target(path) and at.first and at.old == old then
      local line = math.max(1, math.min(at.first, api.nvim_buf_line_count(buf)))
      api.nvim_buf_set_extmark(buf, ns, line - 1, 0, {
        sign_text = sign, sign_hl_group = hl,
        virt_text = { { (' %s %s%s'):format(sign, text:match('[^\n]*'), hint), hl } },
      })
    end
  end
end

function M.mark(notes, buf, path, old)
  M.clear(buf)
  add_marks(notes.items, buf, path, old, '✎', 'DiagnosticInfo', '')
  if notes.comments then add_marks(notes.comments.items, buf, path, old, '●', 'DiagnosticWarn', '  [K]') end
end

return M
