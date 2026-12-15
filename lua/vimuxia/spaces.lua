local core = require('vimuxia.herdr')
local M = {}

-- App documents are machine-local; Core addresses are qualified on this side.
local function params(machine)
  return { name = 'herdr-app', on = machine ~= '' and machine or nil }
end

function M.read(machine, callback)
  core.call('doc.get', params(machine), function(doc, err)
    if err then return callback(nil, err) end
    if doc.value == vim.NIL then doc.value = { spaces = {} } end
    if type(doc.value) ~= 'table' or type(doc.value.spaces) ~= 'table' or not vim.islist(doc.value.spaces) then
      return callback(nil, 'Unrecognized Herdr App layout')
    end
    callback(doc.value.spaces, nil, doc)
  end)
end

local function visit(node, fn)
  local content = node.content
  if type(content) == 'table' and content.terminal then fn(content.terminal) end
  for _, child in ipairs(node.children or {}) do visit(child, fn) end
  for _, float in ipairs(node.floating or {}) do visit(float, fn) end
end

function M.cwd(term)
  local foreground = term.foreground
  local live = type(foreground) == 'table' and foreground.cwd
  return type(live) == 'string' and live ~= '' and live or term.cwd
end

function M.each(space, fn)
  for i, tab in ipairs(space.tabs or {}) do
    local name = tab.name and tab.name ~= '' and tab.name or tostring(i)
    if tab.root then visit(tab.root, function(id) fn(id, tab, name) end) end
  end
end

local function by_id(items, id)
  for index, item in ipairs(items or {}) do
    if item.id == id then return item, index end
  end
end

-- Apply only the requested edit to the latest layout. A concurrent App write
-- must fail the version check rather than be overwritten.
local function edit(machine, change, callback)
  M.read(machine, function(spaces, err, doc)
    if err then return callback(err) end
    local reason = change(spaces)
    if reason then return callback(reason) end
    local write = params(machine)
    write.version, write.value = doc.version, doc.value
    core.call('doc.set', write, function(_, write_err) callback(write_err) end)
  end)
end

function M.rename(row, name, callback)
  edit(row.machine, function(spaces)
    local target = by_id(spaces, row.space.id)
    if not target then return 'Workspace was closed' end
    if row.tab then
      target = by_id(target.tabs, row.tab.id)
      if not target then return 'Tab was closed or moved' end
    end
    if target.name ~= (row.tab or row.space).name then return 'Name changed elsewhere; try again' end
    target.name = name
  end, callback)
end

function M.set_folder(row, folder, callback)
  edit(row.machine, function(spaces)
    local target = by_id(spaces, row.space.id)
    if not target then return 'Workspace was closed' end
    if target.folder ~= row.space.folder then return 'Folder changed elsewhere; try again' end
    target.folder = folder
  end, callback)
end

function M.close(row, terminals, callback)
  local prefix = row.machine == '' and '' or row.machine .. '/'
  local pending = {}
  local function collect(id)
    local address = prefix .. id
    if terminals[address] then pending[address] = true end
  end
  edit(row.machine, function(spaces)
    local space, index = by_id(spaces, row.space.id)
    if not space then return 'Workspace was closed' end
    if row.tab then
      local tab, position = by_id(space.tabs, row.tab.id)
      if not vim.deep_equal(tab, row.tab) then return 'Tab changed; try again' end
      if tab.root then visit(tab.root, collect) end
      table.remove(space.tabs, position)
    else
      if not vim.deep_equal(space, row.space) then return 'Workspace changed; try again' end
      M.each(space, collect)
      table.remove(spaces, index)
    end
    -- A terminal still displayed in another tab must keep running.
    for _, other in ipairs(spaces) do
      M.each(other, function(id) pending[prefix .. id] = nil end)
    end
  end, function(err)
    if err then return callback(err) end
    -- Never terminate a program before the versioned layout write succeeds.
    local failures = {}
    local function stop_next()
      local address = next(pending)
      if not address then
        if #failures > 0 then return callback('Closed, but could not stop ' .. table.concat(failures, '; ')) end
        return callback()
      end
      pending[address] = nil
      core.call('terminal.kill', { terminal = address }, function(_, reason)
        if reason then failures[#failures + 1] = address .. ': ' .. reason end
        stop_next()
      end)
    end
    stop_next()
  end)
end

function M.create(row, name, callback)
  local machine = row.machine
  local cwd = row.term and M.cwd(row.term)
  if not cwd and row.space and row.space.folder ~= '' then cwd = row.space.folder end
  if not cwd and machine == '' then cwd = vim.fn.getcwd() end
  local run = { on = params(machine).on, cwd = cwd, keep = true, no_parent = true, labels = { ['herdr.seen'] = '0' } }
  core.call('terminal.run', run, function(term, err)
    if err then return callback(nil, err) end
    edit(machine, function(spaces)
      local id = term.address:match('[^/]+$')
      local tab_id = 'vx-tab-' .. id
      local pane = { type = 'block', id = 'vx-pane-' .. id, content = { terminal = id } }
      local tab = {
        id = tab_id, name = row.space and name or '',
        root = { id = tab_id, type = 'row', children = { pane } },
      }
      if row.space then
        local target = by_id(spaces, row.space.id)
        if not target then return 'Workspace was closed' end
        target.tabs = target.tabs or {}
        table.insert(target.tabs, tab)
      else
        table.insert(spaces, { id = 'vx-space-' .. id, name = name, folder = term.cwd, tabs = { tab } })
      end
    end, function(reason)
      callback(term, reason and ('Created ' .. term.address .. ' outside the layout: ' .. reason))
    end)
  end)
end

return M
