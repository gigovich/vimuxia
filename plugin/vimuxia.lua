local function command(name, action, desc)
  vim.api.nvim_create_user_command(name, function()
    require('vimuxia')[action]()
  end, { desc = desc })
end

command('Vimuxia', 'open', 'Open or focus the Herdr sidebar')
command('VimuxiaToggle', 'toggle', 'Toggle the Herdr sidebar')
command('VimuxiaAgents', 'agents', 'Show only Herdr agents')
command('VimuxiaFind', 'find', 'Find a Herdr machine, workspace or tab')
command('VimuxiaDetach', 'detach', 'Disconnect the current Herdr terminal')

vim.api.nvim_create_user_command('VimuxiaDiff', function(args)
  require('vimuxia').diff(args.args, args.bang)
end, {
  desc = 'Show changed files of a workspace or folder (! includes nested repositories)',
  nargs = '?', bang = true,
  -- complete = 'dir' would expand ~ here, but the folder can be on another machine.
  complete = function(lead) return vim.fn.getcompletion(lead, 'dir') end,
})
