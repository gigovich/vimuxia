local M = { bin = 'hc' }

local function request(method, params)
  return vim.json.encode({ jsonrpc = '2.0', id = 1, method = method, params = params or vim.empty_dict() }) .. '\n'
end

-- A plain events.subscribe connection becomes notification-only. Short RPCs use
-- separate pipes so a slow remote machine never stalls the event stream.
function M.call(method, params, callback)
  local opts = { stdin = request(method, params), text = true, timeout = 15000 }
  local ok, job = pcall(vim.system, { M.bin, 'connect' }, opts, vim.schedule_wrap(function(out)
    if out.code ~= 0 then
      local err = vim.trim(out.stderr)
      return callback(nil, err ~= '' and err or ('hc connect exited ' .. out.code))
    end
    local decoded, response = pcall(vim.json.decode, out.stdout)
    if not decoded then return callback(nil, 'Invalid response to ' .. method) end
    if response.error then return callback(nil, response.error.message) end
    callback(response.result)
  end))
  if not ok then callback(nil, tostring(job)) end
end

-- machine.exec over a plain connect pipe stops when stdin closes, so use the CLI.
function M.exec(machine, argv, callback)
  local cmd = { M.bin, 'exec', '--json' }
  if machine ~= '' then vim.list_extend(cmd, { '--on', machine }) end
  cmd[#cmd + 1] = '--'
  vim.list_extend(cmd, argv)
  local ok, job = pcall(vim.system, cmd, { text = true }, vim.schedule_wrap(function(out)
    local decoded, result = pcall(vim.json.decode, out.code == 0 and out.stdout or out.stderr)
    if not decoded then return callback(nil, 'hc exec exited ' .. out.code) end
    if result.error then return callback(nil, result.error.message) end
    if result.timed_out then return callback(nil, 'Command timed out') end
    if result.truncated then return callback(nil, 'Command output is too large') end
    result.stdout, result.stderr = vim.base64.decode(result.stdout), vim.base64.decode(result.stderr)
    callback(result)
  end))
  if ok then return job end
  vim.schedule(function() callback(nil, tostring(job)) end)
end

-- Core can wait a minute for an unfinished draft, so there is no timeout here.
function M.send(address, text, callback)
  local cmd = { M.bin, 'send', '--json', address, text }
  local ok, err = pcall(vim.system, cmd, { text = true }, vim.schedule_wrap(function(out)
    if out.code == 0 then return callback() end
    local decoded, result = pcall(vim.json.decode, out.stderr)
    callback(decoded and result.error and result.error.message or 'hc send exited ' .. out.code)
  end))
  if not ok then callback(tostring(err)) end
end

local function update(terminals, event)
  local key, kind, data = event.terminal, event.type, event.data
  local term = terminals[key]
  if kind == 'created' or kind == 'restarted' then
    terminals[key] = data
  elseif kind == 'finished' or kind == 'removed' then
    terminals[key] = nil
  elseif not term then
    return false
  elseif kind == 'lost' then
    term.reason, term.foreground = data.reason, nil
  elseif kind == 'foreground' then
    term.foreground = data
  elseif kind == 'status' then
    term.status = data.status
  elseif kind == 'title' then
    term.title = data.title
  elseif kind == 'turn' then
    term.turn = data.turn
  elseif kind == 'labels' then
    term.labels = data.labels
  else
    return false
  end
  return true
end

function M.subscribe(on_change, on_layout, on_close)
  local terminals, seq, partial, stderr = {}, -1, '', ''
  local stopped, job = false, nil
  local function close(err)
    if stopped then return end
    stopped = true
    if job and job > 0 then vim.fn.jobstop(job) end
    if err then on_close(err) end
  end

  local function receive(_, chunks)
    if stopped then return end
    chunks[1] = partial .. chunks[1]
    partial = chunks[#chunks]
    local changed, reload_hosts = false, false
    for i = 1, #chunks - 1 do
      local ok, msg = pcall(vim.json.decode, chunks[i])
      if not ok then return close('Invalid hc event stream') end
      if msg.error then return close(msg.error.message) end
      local data = msg.result or msg.params
      if msg.result or msg.method == 'missed' then
        seq, terminals = data.seq, {}
        for _, term in ipairs(data.terminals) do
          if term.state == 'live' then terminals[term.address] = term end
        end
        changed, reload_hosts = true, true
      elseif msg.method == 'event' and data.seq > seq then
        seq = data.seq
        if data.type == 'doc' then
          if not reload_hosts and data.data.name == 'herdr-app' then on_layout(data.machine or '') end
        else
          -- Forgetting a machine removes its terminals without a machine event.
          if data.type == 'removed' and data.terminal:find('/', 1, true) then reload_hosts = true end
          changed = update(terminals, data) or changed
        end
      end
    end
    if reload_hosts then on_layout() end
    if changed then on_change(terminals) end
  end

  if vim.fn.executable(M.bin) == 0 then
    close('Cannot find ' .. M.bin)
    return close
  end
  job = vim.fn.jobstart({ M.bin, 'connect' }, {
    on_stdout = receive,
    stderr_buffered = true,
    on_stderr = function(_, data) stderr = vim.trim(table.concat(data, '\n')) end,
    on_exit = function()
      job = nil
      close(stderr ~= '' and stderr or 'Core disconnected')
    end,
  })
  if job > 0 then
    vim.fn.chansend(job, request('events.subscribe'))
  else
    close('Cannot start ' .. M.bin)
  end
  return close
end

return M
