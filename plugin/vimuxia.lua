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
