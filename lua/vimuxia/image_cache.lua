local uv = vim.uv
local M = {}
local dir = vim.fn.stdpath('cache') .. '/vimuxia/images/'
local mib = 1024 * 1024
local default_mb = 64
local limit = default_mb * mib
local max_entries = 512

-- Addresses include the machine. A new Core can reuse t1, even on the same host.
function M.scope(term)
  return vim.fn.sha256(vim.json.encode({
    vim.env.HC_SOCKET or '', vim.env.HC_SESSION or 'default', term.address, term.created_ms,
  }))
end

local function path(scope, id)
  return dir .. scope .. ('-%06x.vxi'):format(id)
end

local function files(visit)
  local scan = uv.fs_scandir(dir)
  if not scan then return end
  while true do
    local name, kind = uv.fs_scandir_next(scan)
    if not name then break end
    if kind == 'file' and #name == 75 and name:match('^%x+%-%x%x%x%x%x%x%.vxi$') then
      visit(dir .. name, name)
    elseif kind == 'file' and name:match('^%.pending%-%w%w%w%w%w%w$') then
      -- A killed Nvim may leave a partial write. Don't race other writers.
      local stat = uv.fs_lstat(dir .. name)
      if stat and os.time() - stat.mtime.sec > 3600 then uv.fs_unlink(dir .. name) end
    end
  end
end

-- mtime is the last successful write or restore. Count allocated blocks too:
-- a collection of tiny thumbnails should not bypass the disk budget.
local function trim()
  local entries, total = {}, 0
  files(function(file)
    local stat = uv.fs_lstat(file)
    if not stat then return end
    local bytes = math.max(stat.size, stat.blocks * 512)
    total = total + bytes
    entries[#entries + 1] = { file = file, bytes = bytes, time = stat.mtime }
  end)
  if total <= limit and #entries <= max_entries then return end
  table.sort(entries, function(a, b)
    if a.time.sec ~= b.time.sec then return a.time.sec < b.time.sec end
    return a.time.nsec < b.time.nsec
  end)
  for i, entry in ipairs(entries) do
    if total <= limit and #entries - i + 1 <= max_entries then break end
    if uv.fs_unlink(entry.file) then total = total - entry.bytes end
  end
end

function M.setup(mb)
  if mb == nil then mb = default_mb end
  assert(type(mb) == 'number' and mb >= 0 and mb % 1 == 0, 'vimuxia: image_cache_mb must be a non-negative integer')
  limit = mb * mib
  trim()
end

function M.enabled()
  return limit > 0
end

function M.drop(scope, id)
  if id then
    uv.fs_unlink(path(scope, id))
  else
    files(function(file, name)
      if vim.startswith(name, scope) then uv.fs_unlink(file) end
    end)
  end
end

-- One atomic record per Kitty ID: placement geometry and checksum, then the
-- original PNG. No terminal commands or paths from the remote PTY are stored.
function M.save(scope, image)
  if limit == 0 then return end
  local payload = table.concat(image.chunks)
  local ok, png = pcall(vim.base64.decode, payload)
  if not ok then return end
  local placement = image.virtual
  local header = ('%d %d %s\n'):format(placement.c, placement.r, vim.fn.sha256(payload))
  local file = path(scope, image.key)
  if #header + #png > limit then
    uv.fs_unlink(file)
    return
  end
  if not uv.fs_stat(dir) and not pcall(vim.fn.mkdir, dir, 'p', 448) then return end
  local fd, tmp = uv.fs_mkstemp(dir .. '.pending-XXXXXX')
  if not fd then return end
  local written = uv.fs_write(fd, { header, png }, 0)
  uv.fs_close(fd)
  if written ~= #header + #png or not uv.fs_rename(tmp, file) then
    uv.fs_unlink(tmp)
    return
  end
  trim()
end

function M.load(scope, id, max_encoded)
  if limit == 0 then return end
  local file = path(scope, id)
  local stat = uv.fs_lstat(file)
  if not stat or stat.type ~= 'file' then return end
  if stat.size > math.min(limit, max_encoded * 3 / 4 + 80) then
    uv.fs_unlink(file)
    return
  end
  local fd = uv.fs_open(file, 'r', 0)
  if not fd then return end
  local data = uv.fs_read(fd, stat.size, 0)
  uv.fs_close(fd)
  if not data then return end
  local cols, rows, digest, offset = data:match('^(%d+) (%d+) (%x+)\n()\137PNG\r\n\26\n')
  cols, rows = tonumber(cols), tonumber(rows)
  if not cols or cols < 1 or cols > 4096 or rows < 1 or rows > 4096 then
    uv.fs_unlink(file)
    return
  end
  local payload = vim.base64.encode(data:sub(offset))
  if #payload > max_encoded or vim.fn.sha256(payload) ~= digest then
    uv.fs_unlink(file)
    return
  end
  local sec, usec = uv.gettimeofday()
  local now = sec + usec / 1e6
  uv.fs_utime(file, now, now)
  local chunks = {}
  for i = 1, #payload, 4096 do chunks[#chunks + 1] = payload:sub(i, i + 4095) end
  return { key = id, chunks = chunks, bytes = #payload, places = {}, virtual = { U = 1, c = cols, r = rows } }
end

return M
