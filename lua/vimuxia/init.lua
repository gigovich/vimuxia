local sidebar = require('vimuxia.sidebar')
local terminal = require('vimuxia.terminal')
local M = { detach = terminal.detach }
local core = require('vimuxia.herdr')
local view

local function visible()
  return view and vim.api.nvim_win_is_valid(view.win)
    and vim.api.nvim_win_get_buf(view.win) == (view.tree or view).buf
end

function M.setup(opts)
  opts = opts or {}
  for key in pairs(opts) do
    assert(key == 'hc' or key == 'max_hidden' or key == 'image_cache_mb'
      or key == 'numbers' or key == 'number_timeout_ms',
      'vimuxia: unknown option ' .. key .. '; manage machines with hc machine')
  end
  local bin = opts.hc or 'hc'
  assert(type(bin) == 'string' and bin ~= '', 'vimuxia: hc must be an executable path')
  assert(opts.numbers == nil or type(opts.numbers) == 'boolean', 'vimuxia: numbers must be a boolean')
  local timeout = opts.number_timeout_ms
  assert(timeout == nil or (type(timeout) == 'number' and timeout > 0 and timeout % 1 == 0),
    'vimuxia: number_timeout_ms must be a positive integer')
  terminal.set_cache_limit(opts.max_hidden)
  require('vimuxia.image_cache').setup(opts.image_cache_mb)
  if visible() then sidebar.close(view) end
  core.bin = bin
  sidebar.number_timeout = opts.numbers ~= false and timeout
end

local function show(agents)
  if visible() then
    return sidebar.focus(view, agents)
  end
  view = sidebar.open(agents)
  return true
end

function M.toggle()
  if visible() then
    sidebar.close(view)
  else
    M.open()
  end
end

function M.open() show(false) end
function M.agents() show(true) end

function M.focus_active()
  if visible() then
    if not sidebar.focus(view, false) then return end
  else
    view = sidebar.open(false)
  end
  sidebar.reveal(view)
end

function M.diff(folder, nested)
  local selected = visible() and vim.api.nvim_get_current_win() == view.win
  -- The sidebar can have another local directory than the window that ran the command.
  local opts = { selected = selected, folder = folder ~= '' and folder or nil, nested = nested, cwd = vim.fn.getcwd() }
  if show(false) then sidebar.diff(view, opts) end
end

function M.find()
  if visible() then
    if sidebar.focus(view, false) then sidebar.find(view) end
  else
    sidebar.find(nil, function(loaded) view = sidebar.open(false, loaded) end)
  end
end

return M
