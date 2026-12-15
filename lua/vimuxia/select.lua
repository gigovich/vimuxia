local M = {}
local labels = {}

-- Every typed word must match, as in most fuzzy pickers.
function M.complete(text)
  return vim.trim(text) == '' and labels or vim.fn.matchfuzzy(labels, text)
end

-- Like vim.ui.select. Without a picker plugin, Nvim shows only a numbered list, so ask with
-- fuzzy completion instead. Text that looks like a path goes to opts.path, when given.
function M.select(items, opts, on_choice)
  if not debug.getinfo(vim.ui.select, 'S').source:find('vim/ui.lua', 1, true) then
    return vim.ui.select(items, opts, on_choice)
  end
  local by_label, outer, wildmode = {}, labels, vim.o.wildmode
  labels = {}
  for i, item in ipairs(items) do
    -- The input is one line, and equal labels must stay different.
    local label = vim.trim((opts.format_item(item):gsub('%s+', ' ')))
    if by_label[label] then label = label .. ' #' .. i end
    labels[i], by_label[label] = label, item
  end
  -- Waiting for input does not redraw earlier changes.
  vim.cmd.redraw()
  -- A 'longest' in 'wildmode' would replace the typed text.
  vim.o.wildmode = 'full'
  -- Ctrl-C is an error here.
  local ok, text = pcall(vim.fn.input, {
    prompt = opts.prompt:gsub(':$', '') .. ' (Tab: show matches)\n> ',
    completion = "customlist,v:lua.require'vimuxia.select'.complete",
  })
  vim.o.wildmode, labels = wildmode, outer
  vim.cmd.redraw()
  text = ok and vim.trim(text) or ''
  if text == '' then return on_choice() end
  if by_label[text] then return on_choice(by_label[text]) end
  if opts.path and text:find('^[~/]') then return opts.path(text) end
  vim.notify(('Vimuxia: no "%s" in the list; press Tab to choose a match'):format(text), vim.log.levels.WARN)
  on_choice()
end

return M
