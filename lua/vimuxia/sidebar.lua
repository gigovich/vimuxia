local api = vim.api
local core = require('vimuxia.herdr')
local diff = require('vimuxia.diff')
local spaces = require('vimuxia.spaces')
local terminal = require('vimuxia.terminal')
local ns = api.nvim_create_namespace('vimuxia')
local active_ns = api.nvim_create_namespace('vimuxia.active')
-- Keep folds across sidebar toggles, independent of Herdr's shared layout.
local collapsed = {}
local states = {
  blocked = { '󰀨', 'DiagnosticWarn' },
  error = { '󰅙', 'DiagnosticError' },
  working = { '󰦖', 'DiagnosticInfo' },
  done = { '󰗠', 'DiagnosticOk' },
  idle = { '󰒲', 'Comment' },
}
local connections = { connected = '󰌘', connecting = '', needs_login = '', unreachable = '󰌙' }
local programs = {
  bash = '', zsh = '', fish = '󰈺', sh = '', pwsh = '', tmux = '', ssh = '󰢩',
  nvim = '', vim = '', git = '', lazygit = '', docker = '', node = '', npm = '',
  python = '', python3 = '', ruby = '', go = '', cargo = '',
}
local M = {}

local function text(value)
  if type(value) == 'string' and value ~= '' then return value end
end

local function inferred_name(space, term, tab_name)
  -- Herdr App publishes the displayed workspace and tab together. Strip the
  -- exact suffix so names containing " / " survive intact.
  local where = text(term.labels.where)
  if where and term.labels['herdr.space'] == space.id then
    local suffix = ' / ' .. tab_name
    if #where > #suffix and vim.endswith(where, suffix) then
      return where:sub(1, -#suffix - 1)
    end
  end
  local cwd = text(spaces.cwd(term))
  if cwd then return vim.fs.basename(cwd) end
end

local function describe(term, tab)
  local status = type(term.status) == 'table' and term.status or {}
  local state = status.state
  local seen = tonumber(term.labels['herdr.seen'])
  if seen and (state == 'idle' or state == 'done') then
    state = term.turn > seen and 'done' or 'idle'
  end
  local foreground = type(term.foreground) == 'table' and term.foreground or {}
  local program = text(status.app) or text(foreground.name) or text(term.template)
    or (term.argv[1] and vim.fs.basename(term.argv[1])) or text(term.name) or 'shell'
  local agent = state or text(term.template)
  local icon = agent and '󰚩' or programs[program] or '󰆍'
  return (tab and text(tab.name)) or program, state, icon, agent and 'DiagnosticHint' or 'Identifier'
end

local unknown_state = { '', 'Comment' }

local function highlight_active(view)
  local line = view.locations[terminal.active]
  if not line then
    api.nvim_buf_del_extmark(view.buf, active_ns, 1)
    return
  end
  local row = view.rows[line]
  local col = row.term and 2 or row.space and 1 or 0
  api.nvim_buf_set_extmark(view.buf, active_ns, line - 1, col, {
    id = 1,
    line_hl_group = 'Visual',
    virt_text = { { '', 'DiagnosticOk' } },
    virt_text_pos = 'overlay',
    hl_mode = 'combine',
  })
  return line
end

local function valid(view)
  if not view.win then return api.nvim_win_is_valid(view.origin) end
  return api.nvim_win_is_valid(view.win) and api.nvim_win_get_buf(view.win) == view.buf
end

local rebuild

local function pick(view)
  local tree = view
  if view.win and next(collapsed) then
    -- The windowless tree used by <leader>vf includes every matching tab.
    tree = { hosts = view.hosts, terminals = view.terminals, agents = view.agents, rows = {} }
    rebuild(tree)
  end
  local items = {}
  local host, workspace
  for line = 1, #tree.lines do
    local row = tree.rows[line]
    if row then
      local label
      if row.term then
        local path = row.space and workspace or host
        label = path .. '  ›  ' .. vim.trim(tree.lines[line])
        local state = tree.statuses[line]
        if state then label = label .. '  ' .. (states[state] or unknown_state)[1] end
      elseif row.space then
        workspace = host .. '  ›  ' .. vim.trim(tree.lines[line])
        label = workspace
      else
        host = row.machine == '' and '  Local' or '  ' .. row.machine
        label = host
      end
      local rank = row.term and 1 or row.space and 2 or 3
      items[#items + 1] = { key = row.key, label = label, rank = rank }
    end
  end
  require('vimuxia.select').select(items, {
    prompt = 'Vimuxia: machine / workspace / tab',
    format_item = function(item) return item.label end,
    -- Snacks prepends the result index, which would also match numeric tab names.
    snacks = {
      format = 'text',
      matcher = { sort_empty = true },
      sort = { fields = { 'rank', 'score:desc', 'idx' } },
      transform = function(item) item.text = item.item.label end,
    },
  }, function(item)
    if not item or not valid(view) then
      if not view.win then view.stop() end
      return
    end
    -- Resolve by key: Core may have reordered the rows while searching.
    local row = view.rows[view.locations[item.key]]
    if row and not view.win then
      -- Only a heading needs a sidebar. Hand it the existing subscription.
      api.nvim_set_current_win(view.origin)
      if not row.term then
        view.on_show(view)
        row = view.rows[view.locations[item.key]]
      end
    end
    if not view.win then view.stop() end
    -- Each hidden entry points to its nearest visible ancestor.
    while row and row.key ~= item.key do
      collapsed[row.key] = nil
      rebuild(view)
      row = view.rows[view.locations[item.key]]
    end
    if not row then
      vim.notify('Vimuxia: selection is no longer available', vim.log.levels.INFO)
      return
    end
    if view.win then
      api.nvim_set_current_win(view.win)
      api.nvim_win_set_cursor(view.win, { view.locations[item.key], 0 })
    end
    if row.term then terminal.open(row.term, view.win) end
  end)
end

local function try_pick(view)
  -- A cold open receives the terminal snapshot before the per-machine layouts.
  view.find_pending = nil
  if view.error or api.nvim_get_current_win() ~= (view.win or view.origin) then
    if not view.win then view.stop() end
    if view.error then vim.notify('Vimuxia: ' .. view.error, vim.log.levels.ERROR) end
    return
  end
  if #view.hosts == 0 then
    view.find_pending = true
    return
  end
  for _, host in ipairs(view.hosts) do
    if host.state == 'connected' and not host.spaces and not host.error then
      view.find_pending = true
      return
    end
  end
  pick(view)
end

-- Returns nothing until the layout of the terminal's machine is known.
local function active_row(view)
  local address = terminal.active
  if not address then return { machine = '' } end
  local machine = address:match('^([^/]+)/') or ''
  local prefix = machine == '' and '' or machine .. '/'
  if #view.hosts == 0 then return end
  local row = { machine = machine, term = view.terminals and view.terminals[address] }
  for _, host in ipairs(view.hosts) do
    if host.name == machine then
      if host.state == 'connected' and not host.spaces and not host.error then return end
      for _, space in ipairs(host.spaces or {}) do
        spaces.each(space, function(id) if prefix .. id == address then row.space = space end end)
      end
    end
  end
  return row
end

local function try_diff(view)
  local row = active_row(view)
  if not row and not view.error then return end
  local opts = view.diff_pending
  view.diff_pending = nil
  if view.error then return vim.notify('Vimuxia: ' .. view.error, vim.log.levels.ERROR) end
  if api.nvim_get_current_win() == view.win then diff.open(view, row, opts) end
end

local function try_reveal(view)
  local row = active_row(view)
  if not row then
    if view.error then view.reveal_pending = nil end
    return
  end
  view.reveal_pending = nil
  if not view.win or not api.nvim_win_is_valid(view.win) then return end
  local prefix = row.machine == '' and '' or row.machine .. '/'
  local changed = false
  if collapsed[prefix] then collapsed[prefix] = nil; changed = true end
  if row.space then
    local key = prefix .. 'space/' .. row.space.id
    if collapsed[key] then collapsed[key] = nil; changed = true end
  end
  if changed then rebuild(view) end
  local line = terminal.active and view.locations[terminal.active]
  if line then api.nvim_win_set_cursor(view.win, { line, 0 }) end
end

rebuild = function(view)
  local pos = view.win and api.nvim_win_get_cursor(view.win)[1] or 1
  local current = view.rows[pos]
  local rows, lines, highlights, locations, statuses = {}, {}, {}, {}, {}
  local first, selected
  local function mark(start, length, hl)
    if view.win then highlights[#highlights + 1] = { #lines - 1, start, start + length, hl } end
  end
  local function add(line, hl, row)
    lines[#lines + 1] = line:gsub('%c', ' ')
    if hl then mark(0, #line, hl) end
    if not row then return end
    rows[#lines] = row
    locations[row.key] = #lines
    if row.term then first = first or #lines end
    if current and current.key == row.key then selected = #lines end
  end

  add(view.agents and '   AGENTS' or '   VIMUXIA', 'Title')
  if view.error then add('   ' .. view.error, 'DiagnosticError') end
  if not view.terminals and not view.error then add('   Connecting…', 'Comment') end
  local groups = {}
  for address, term in pairs(view.terminals or {}) do
    if not view.agents or type(term.status) == 'table' or text(term.template) then
      local machine = address:match('^([^/]+)/') or ''
      groups[machine] = groups[machine] or {}
      groups[machine][address] = term
    end
  end
  local function add_host(host)
    local machine = host.name
    local prefix = machine == '' and '' or machine .. '/'
    local remaining = groups[machine] or {}
    local function show(term, space, tab)
      local name, state, icon, icon_hl = describe(term, tab)
      local head = '     ' .. icon .. '  '
      local pin = text(term.labels['herdr.pinned']) and '  󰐃' or ''
      add(head .. name .. pin, nil, {
        key = term.address, machine = machine, space = space, tab = tab, term = term, name = name,
      })
      mark(5, #icon, icon_hl)
      mark(#head, #name, 'Directory')
      if state then statuses[#lines] = state end
      if pin ~= '' then mark(#head + #name, #pin, 'Special') end
      remaining[term.address] = nil
    end
    add('')
    local name = machine == '' and '   Local' or '   ' .. machine
    local link = connections[host.state] or ''
    local connected = host.state == 'connected'
    local connection = '  ' .. link .. (connected and '' or ' ' .. host.state)
    local folded = view.win and collapsed[prefix]
    add(name .. connection .. (folded and '  ' or ''), nil, { key = prefix, machine = machine })
    mark(0, #name, 'Directory')
    mark(#name, #connection, connected and 'DiagnosticOk' or 'DiagnosticWarn')
    if folded then
      for address in pairs(remaining) do locations[address] = #lines end
      for _, space in ipairs(host.spaces or {}) do locations[prefix .. 'space/' .. space.id] = #lines end
      return
    end
    if host.error then
      add('     ' .. host.error, 'DiagnosticError')
    end
    local empty = not next(remaining)
    for _, space in ipairs(host.spaces or {}) do
      local key = prefix .. 'space/' .. space.id
      local folded = view.win and collapsed[key]
      local header
      local name = text(space.name)
      local function heading()
        name = name or (text(space.folder) and vim.fs.basename(space.folder)) or space.id
        local label = folded and ('     ' .. name .. '  ') or ('     ' .. name)
        add(label, 'Special', {
          key = key, machine = machine, space = space, name = name,
        })
        header = #lines
      end
      spaces.each(space, function(id, tab, tab_name)
        local address = prefix .. id
        -- Pick the same first live terminal even when the agents filter hides it.
        if not name and view.terminals and view.terminals[address] then
          name = inferred_name(space, view.terminals[address], tab_name)
        end
        local term = remaining[address]
        if term then
          if not header then heading() end
          if folded then
            -- Keep active highlighting on the heading, not in Other terminals.
            locations[address] = header
            remaining[address] = nil
          else
            show(term, space, tab)
          end
        end
      end)
      if not header and not view.agents then heading() end
    end
    if empty and connected then
      add(view.agents and '   󱚧  No agents' or '     No terminals', 'Comment')
    elseif next(remaining) then
      if host.spaces and #host.spaces > 0 then add('     Other terminals', 'Comment') end
      local addresses = vim.tbl_keys(remaining)
      table.sort(addresses)
      for _, address in ipairs(addresses) do show(remaining[address]) end
    end
  end
  for _, host in ipairs(view.hosts) do add_host(host) end
  view.rows, view.locations = rows, locations
  if view.win and vim.deep_equal(view.lines, lines) and vim.deep_equal(view.statuses, statuses) then
    highlight_active(view)
    return
  end
  view.lines, view.statuses = lines, statuses
  if not view.win then return end
  vim.bo[view.buf].modifiable = true
  api.nvim_buf_set_lines(view.buf, 0, -1, false, lines)
  vim.bo[view.buf].modifiable = false
  api.nvim_buf_clear_namespace(view.buf, ns, 0, -1)
  api.nvim_buf_set_extmark(view.buf, ns, 0, 0, {
    virt_text = { { ' ? Help ', 'Comment' } }, virt_text_pos = 'eol_right_align',
  })
  for _, span in ipairs(highlights) do
    api.nvim_buf_set_extmark(view.buf, ns, span[1], span[2], { end_col = span[3], hl_group = span[4] })
  end
  -- Only selectable rows get numbers. Keep the status column even on rows
  -- without an agent so all numbers share the same right edge.
  local numbers = view.number_timeout and {}
  view.number_lines = numbers
  for line = 1, #lines do
    local state = statuses[line]
    if state or (numbers and rows[line]) then
      local chunks = {}
      if numbers then
        numbers[#numbers + 1] = line
        chunks[1] = { (' %2d'):format(#numbers), 'LineNr' }
      end
      if state then
        local style = states[state] or unknown_state
        chunks[#chunks + 1] = { ' ' .. style[1] .. ' ', style[2] }
      else
        chunks[2] = { '   ' }
      end
      api.nvim_buf_set_extmark(view.buf, ns, line - 1, 0, {
        virt_text = chunks, virt_text_pos = 'right_align', hl_mode = 'combine',
      })
    end
  end
  local active = highlight_active(view)
  -- A layout refresh (including the initial selection) isn't a user selection.
  view.cursor = selected or active or first or math.min(pos, #lines)
  api.nvim_win_set_cursor(view.win, { view.cursor, 0 })
end

-- Running agents of the row's workspace, or of its whole machine when there are none.
function M.agents(view, row)
  local tree = { hosts = view.hosts, terminals = view.terminals, agents = true, rows = {} }
  rebuild(tree)
  local all, own = {}, {}
  for line = 1, #tree.lines do
    local item = tree.rows[line]
    if item and item.term and item.machine == row.machine then
      local state = tree.statuses[line] and ', ' .. tree.statuses[line] or ''
      local label = ('%s (%s%s)  %s'):format(item.name, item.key, state, spaces.cwd(item.term) or '')
      local agent = { address = item.key, label = label }
      all[#all + 1] = agent
      if row.space and item.space and item.space.id == row.space.id then own[#own + 1] = agent end
    end
  end
  return #own > 0 and own or all
end

local function render(view)
  if not valid(view) then
    if not view.win then view.stop() end
    return
  end
  rebuild(view)
  if view.reveal_pending then try_reveal(view) end
  if view.find_pending then try_pick(view) end
  if view.diff_pending then try_diff(view) end
end

local function connect(view)
  if view.stop then view.stop() end
  local active = true
  local function read(host)
    if host.state ~= 'connected' then return end
    host.request = (host.request or 0) + 1
    local request = host.request
    spaces.read(host.name, function(list, err)
      if not active or host.request ~= request then return end
      host.spaces, host.error = list, err
      render(view)
    end)
  end
  local generation = 0
  local function layout(machine)
    if machine then
      for _, host in ipairs(view.hosts) do
        if host.name == machine then read(host) end
      end
      return
    end
    generation = generation + 1
    local request = generation
    core.call('machine.list', nil, function(result, err)
      if not active or generation ~= request then return end
      view.error = err
      view.hosts = { { name = '', state = 'connected' } }
      if result then vim.list_extend(view.hosts, result.machines) end
      for _, host in ipairs(view.hosts) do read(host) end
      render(view)
    end)
  end
  view.error = nil
  render(view)
  local stop = core.subscribe(function(terminals)
    view.terminals = terminals
    render(view)
  end, layout, function(err)
    active = false
    view.error, view.terminals, view.hosts = err, nil, {}
    render(view)
  end)
  view.stop = function()
    active = false
    stop()
  end
end

local function create(view, row)
  local kind = row.space and 'tab' or 'space'
  vim.ui.input({ prompt = 'New Herdr ' .. kind .. ' name: ' }, function(name)
    if not name or vim.trim(name) == '' then return end
    spaces.create(row, name, function(term, err)
      if err then vim.notify('Vimuxia: ' .. err, vim.log.levels.ERROR) end
      if not term or not api.nvim_buf_is_valid(view.buf) then return end
      view.agents = false
      if not row.term then collapsed[row.key] = nil end
      render(view)
      if api.nvim_get_current_win() == view.win then terminal.open(term, view.win) end
    end)
  end)
end

local function report_error(err)
  if err then vim.notify('Vimuxia: ' .. err, vim.log.levels.ERROR) end
end

local function rename(row)
  local kind = row.tab and 'tab' or 'workspace'
  vim.ui.input({ prompt = 'Rename Herdr ' .. kind .. ': ', default = row.name }, function(input)
    local name = vim.trim(input or '')
    if name == '' or name == row.name then return end
    spaces.rename(row, name, report_error)
  end)
end

local function close_item(row, terminals)
  local host = row.machine == '' and 'Local' or row.machine
  local target = row.tab and ('tab "%s"'):format(row.name)
    or ('workspace "%s" (%d tabs)'):format(row.name, #(row.space.tabs or {}))
  local prompt = ('Close %s on %s?\nPrograms in all its panes will be stopped.'):format(target, host)
  if vim.fn.confirm(prompt, '&No\n&Yes', 1, 'Question') == 2 then
    spaces.close(row, terminals, report_error)
  end
end

function M.close(view)
  if view.tree and not diff.close(view) then return end
  local tab = api.nvim_win_get_tabpage(view.win)
  if vim.fn.winlayout(api.nvim_tabpage_get_number(tab))[1] == 'leaf' then
    api.nvim_buf_delete(api.nvim_win_get_buf(view.win), { force = true })
  else
    api.nvim_win_close(view.win, true)
  end
end

function M.find(view, on_show)
  if not view then
    view = { hosts = {}, rows = {}, origin = api.nvim_get_current_win(), on_show = on_show }
    connect(view)
  end
  try_pick(view)
end

function M.diff(view, opts)
  local row = opts.selected and view.rows[api.nvim_win_get_cursor(view.win)[1]]
  if row then return diff.open(view, row, opts) end
  view.diff_pending = opts
  try_diff(view)
end

local function show_help(bindings)
  local lines, width = {}, 0
  for i, binding in ipairs(bindings) do
    lines[i] = ('  %-7s%s  '):format(binding.key, binding.desc)
    width = math.max(width, #lines[i])
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  for i, binding in ipairs(bindings) do
    api.nvim_buf_set_extmark(buf, ns, i - 1, 2, { end_col = 2 + #binding.key, hl_group = 'Special' })
  end

  width = math.min(width, math.max(1, vim.o.columns - 4))
  local height = math.min(#lines, math.max(1, vim.o.lines - 4))
  local win = api.nvim_open_win(buf, true, {
    relative = 'editor', style = 'minimal', border = 'rounded',
    title = ' Vimuxia · Sidebar ', title_pos = 'center',
    footer = ' ? / q / Esc  close ', footer_pos = 'right',
    width = width, height = height,
    row = math.floor((vim.o.lines - height - 2) / 2),
    col = math.floor((vim.o.columns - width - 2) / 2),
  })
  local function close()
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  for _, key in ipairs({ '?', 'q', '<Esc>' }) do
    vim.keymap.set('n', key, close, { buffer = buf, desc = 'Close Vimuxia help' })
  end
  api.nvim_create_autocmd('WinLeave', { buffer = buf, once = true, callback = vim.schedule_wrap(close) })
end

local function number_keys(view, bindings, preview)
  local buf, prefix, expires = view.buf, 0, 0
  local function reset() prefix = 0 end
  local function input(digit)
    local now = vim.uv.now()
    local number = now < expires and prefix * 10 + digit or digit
    local line = view.number_lines[number]
    if not line then return reset() end
    api.nvim_win_set_cursor(view.win, { line, 0 })
    preview()
    -- Jump on every digit. Only keep prefixes that can reach a longer number.
    prefix = number * 10 <= #view.number_lines and number or 0
    expires = now + view.number_timeout
  end

  local desc = 'Jump to a numbered machine, workspace or tab'
  bindings[#bindings + 1] = { key = '0-9', desc = desc }
  for i = 0, 9 do
    vim.keymap.set('n', tostring(i), function() input(i) end, { buffer = buf, desc = desc, nowait = true })
  end
  vim.keymap.set('n', '<Esc>', reset, { buffer = buf, desc = 'Start a new number' })
  api.nvim_create_autocmd({ 'WinLeave', 'BufLeave', 'ModeChanged' }, { buffer = buf, callback = reset })
  api.nvim_create_autocmd('CursorMoved', { buffer = buf, callback = function()
    if prefix ~= 0 and api.nvim_win_get_cursor(view.win)[1] ~= view.number_lines[prefix] then reset() end
  end })
  return reset
end

-- Shared by the workspace list and the diff tree. The buffer must be in the window.
function M.prepare(view, buf, on_click)
  vim.bo[buf].filetype = 'vimuxia'
  local wo = vim.wo[view.win][0]
  wo.number, wo.relativenumber, wo.wrap, wo.winfixwidth = false, false, false, true
  wo.signcolumn, wo.cursorline, wo.foldcolumn = 'no', true, '0'
  wo.statusline = '   Vimuxia'

  local bindings = {}
  vim.keymap.set('n', '?', function() show_help(bindings) end, { buffer = buf, desc = 'Vimuxia sidebar help' })
  -- The press focuses the sidebar even from Terminal mode. Handle release
  -- here so clicks in other buffers need no global mouse mapping.
  local function click()
    local mouse = vim.fn.getmousepos()
    -- getmousepos().line clamps clicks below EOF to the last tab.
    if mouse.winid == view.win and mouse.screenrow == vim.fn.screenrow() then on_click() end
  end
  local mouse_opts = { buffer = buf, desc = 'Select or toggle the clicked line' }
  vim.keymap.set('n', '<LeftRelease>', click, mouse_opts)
  -- Rapid toggles should not select a word or line in Visual mode.
  for count = 2, 4 do
    vim.keymap.set('n', '<' .. count .. '-LeftMouse>', '<LeftMouse>', mouse_opts)
    vim.keymap.set('n', '<' .. count .. '-LeftRelease>', click, mouse_opts)
  end
  return function(key, desc, fn)
    bindings[#bindings + 1] = { key = key == '<CR>' and 'Enter' or key, desc = desc }
    vim.keymap.set('n', key, fn, { buffer = buf, desc = desc })
  end, bindings
end

function M.open(agents, loaded)
  local view = loaded or { hosts = {}, rows = {} }
  view.agents, view.buf = agents, api.nvim_create_buf(false, true)
  view.number_timeout = M.number_timeout
  if view.number_timeout == nil then view.number_timeout = 1000 end
  local buf = view.buf
  vim.bo[buf].bufhidden = 'wipe'
  view.win = api.nvim_open_win(buf, true, { split = 'left', win = -1, width = 31 })
  local reset_number
  local function selected()
    return view.rows[api.nvim_win_get_cursor(0)[1]]
  end
  local shown = {}
  local function preview()
    view.cursor = api.nvim_win_get_cursor(view.win)[1]
    local row = view.rows[view.cursor]
    if not row or not row.term then return end
    -- As in the diff list, avoid opening a viewer for every row scrolled past.
    vim.defer_fn(function()
      if not valid(view) or api.nvim_get_current_win() ~= view.win then return end
      local current = selected()
      if current and current.key == row.key then terminal.preview(current.term, view.win, shown) end
    end, 80)
  end
  api.nvim_create_autocmd('CursorMoved', { buffer = buf, callback = function()
    if api.nvim_get_current_win() == view.win and api.nvim_win_get_cursor(view.win)[1] ~= view.cursor then preview() end
  end })
  api.nvim_create_autocmd({ 'WinLeave', 'BufLeave' }, { buffer = buf, callback = function()
    terminal.stop_preview()
    shown = {}
  end })
  local function open_selected(direction)
    if reset_number then reset_number() end
    local row = selected()
    if not row then return end
    if row.term then
      if direction then terminal.restore_preview(shown) end
      terminal.open(row.term, view.win, direction)
    elseif not direction then
      collapsed[row.key] = not collapsed[row.key] or nil
      render(view)
    end
  end
  local map, bindings = M.prepare(view, buf, function()
    local row = selected()
    if row and row.term then preview() else open_selected() end
  end)
  if view.number_timeout then reset_number = number_keys(view, bindings, preview) end
  map('/', 'Find machine, workspace or tab', function() M.find(view) end)
  map('<CR>', 'Enter terminal or fold machine/workspace', function() open_selected() end)
  map('v', 'Open terminal to the right', function() open_selected('right') end)
  map('h', 'Read terminal history', function()
    local row = selected()
    if row and row.term then terminal.history(row.term, view.win) end
  end)
  map('n', 'New space on machine or tab in space', function()
    local row = selected()
    if row then create(view, row) end
  end)
  local function layout_action(key, desc, action)
    map(key, desc, function()
      local row = selected()
      if not row or not row.space then
        vim.notify('Vimuxia: select a workspace or a terminal in a tab', vim.log.levels.INFO)
        return
      end
      action(row, view.terminals)
    end)
  end
  layout_action('R', 'Rename tab or workspace', rename)
  layout_action('x', 'Close tab or workspace', close_item)
  layout_action('c', 'Set folder of the workspace', function(row) diff.set_folder(view, row) end)
  layout_action('D', 'Show changed files', function(row) diff.open(view, row) end)
  map('a', 'Toggle agents only', function() M.focus(view, not view.agents) end)
  map('r', 'Reconnect to herdr-core', function() connect(view) end)
  map('q', 'Close sidebar', function() M.close(view) end)
  if loaded then
    view.origin, view.on_show, view.lines = nil, nil, nil
    render(view)
  else
    connect(view)
  end
  local focus = api.nvim_create_autocmd('User', {
    pattern = 'VimuxiaActiveChanged',
    callback = function()
      local line = highlight_active(view)
      if line and valid(view) then api.nvim_win_set_cursor(view.win, { line, 0 }) end
    end,
  })
  api.nvim_create_autocmd('BufWipeout', {
    buffer = buf, once = true,
    callback = function()
      api.nvim_del_autocmd(focus)
      view.stop()
      view.rows, view.hosts, view.terminals, view.stop = {}, {}, nil, nil
      view.lines, view.locations, view.statuses = nil, nil, nil
    end,
  })
  return view
end

function M.focus(view, agents)
  if view.tree and not diff.close(view) then return false end
  api.nvim_set_current_win(view.win)
  view.agents = agents
  view.reveal_pending = nil
  render(view)
  return true
end

-- Keep the sidebar focused on the terminal that was open when it was opened.
function M.reveal(view)
  view.reveal_pending = true
  if valid(view) then try_reveal(view) end
end

return M
