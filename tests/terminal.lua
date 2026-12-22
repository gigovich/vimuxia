-- Run: nvim --clean --headless --cmd 'set rtp+=.' -l tests/terminal.lua
local api = vim.api
local sidebar = api.nvim_open_win(api.nvim_create_buf(false, true), false, { split = 'left', width = 25 })
local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
vim.bo[buf].bufhidden = 'hide'
vim.wo.winbar = ' Herdr'
api.nvim_create_autocmd('TermOpen', { buffer = buf, once = true, callback = function()
  vim.wo.signcolumn = 'yes'
end })

-- Draw an alternate-screen prompt using the size the application actually sees.
local job = require('vimuxia.graphics').start(buf, { address = 'test' }, { '/bin/sh', '-c', [[
  stty -echo -onlcr
  printf '\033[?1049hready'
  while read -r label; do
    set -- $(stty size)
    # The initial snapshot uses literal text. Claude's focused redraw uses
    # REP for the interior, with a final literal cell before cursor-down.
    if [ "$label" = focused ]; then
      # Wait for the viewer between fragments, even on a fast local PTY.
      printf '\033[H\033[2J─\033[%s' "$(($2 - 2))"
      read -r ack
      printf 'b─\r\033[B❯ focused\r\033[B─'
      read -r ack
      printf '\033[%sb\r\033[Bfooter' "$(($2 - 1))"
      continue
    elif [ "$label" = visible ]; then
      rule=$(awk -v n="$2" 'BEGIN { while (n--) printf "─" }')
    else
      rule=$(printf '─\033[%sb─' "$(($2 - 2))")
    fi
    printf '\033[H\033[2J%s\r\033[B❯ %s\r\033[B%s\r\033[Bfooter' "$rule" "$label" "$rule"
  done
]] })
assert(job > 0)
local function wait_for(text)
  assert(vim.wait(2000, function()
    return vim.tbl_contains(api.nvim_buf_get_lines(buf, 0, 8, false), text)
  end), vim.inspect(api.nvim_buf_get_lines(buf, 0, 8, false)))
end
local function check(label, width)
  local rule = ('─'):rep(width)
  local lines = api.nvim_buf_get_lines(buf, 0, 4, false)
  assert(vim.deep_equal(lines, { rule, '❯ ' .. label, rule, 'footer' }), vim.inspect(lines))
end
wait_for('ready')
local width = api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
api.nvim_chan_send(job, 'visible\n')
wait_for('footer')
check('visible', width)
api.nvim_chan_send(job, 'focused\n')
wait_for('─')
api.nvim_chan_send(job, '\n')
wait_for('❯ focused')
api.nvim_chan_send(job, '\n')
wait_for('footer')
check('focused', width)

-- Both operations occur before the next WinResized. The application keeps
-- painting while hidden, then the original split width returns before re-entry.
api.nvim_win_set_width(sidebar, 26)
api.nvim_win_set_buf(win, api.nvim_create_buf(false, true))
api.nvim_chan_send(job, 'hidden\n')
wait_for('❯ hidden')
api.nvim_win_set_width(sidebar, 25)
api.nvim_win_set_buf(win, buf)
check('hidden', width - 1)
vim.schedule(function() api.nvim_chan_send(job, 'restored\n') end)
wait_for('❯ restored')
check('restored', width)
api.nvim_buf_delete(buf, { force = true })
print('terminal: ok')
