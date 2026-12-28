-- Run: nvim --clean --headless --cmd 'set rtp+=.' -l tests/graphics.lua
local api = vim.api
local tmp = vim.uv.fs_realpath(vim.fn.tempname():match('.*/')) .. '/vimuxia-graphics-test'
local stdpath = vim.fn.stdpath
vim.fn.stdpath = function(what) return what == 'cache' and (tmp .. '/cache') or stdpath(what) end
vim.fn.delete(tmp, 'rf')

local image_cache = require('vimuxia.image_cache')
local image_history = require('vimuxia.image_history')
local graphics = require('vimuxia.graphics')

local function eq(expected, actual)
  assert(vim.deep_equal(expected, actual), 'expected ' .. vim.inspect(expected) .. '\ngot ' .. vim.inspect(actual))
end
local function count(hay, needle)
  local n, pos = 0, 1
  while true do
    local first, last = hay:find(needle, pos, true)
    if not first then return n end
    n, pos = n + 1, last + 1
  end
end

local cell = vim.fn.nr2char(0x10eeee)
local function foreground(id)
  return math.floor(id / 65536) % 256, math.floor(id / 256) % 256, id % 256
end
local function sgr(id)
  return ('\27[38;2;%d;%d;%dm'):format(foreground(id))
end

-- Kitty Unicode placeholders recover the image ID from the foreground RGB.
local id = 0x123456
local visits = {}
image_history.each(sgr(id) .. cell .. cell .. '\27[0m' .. cell, function(key, run)
  visits[#visits + 1] = { key, count(run, cell) }
end)
eq({ { id, 2 } }, visits)

local frame = {}
assert(not image_history.append(frame, '\27[?25lhello'))
assert(not image_history.append(frame, '\27[3'))
assert(image_history.append(frame, 'g\27[1;1Hready'))
eq('\27[?25lhello\27[3g\27[1;1Hready', table.concat(frame))

frame = {}
assert(not image_history.append(frame, '\27[3gabc'))
assert(image_history.append(frame, '\27[1;1H'))
frame = {}
assert(not image_history.append(frame, '\27[3gorphan'))
assert(image_history.append(frame, '\27[1;1H'))

-- Image cache: atomic save/load, scope isolation, corruption rejection, size limit.
image_cache.setup(1)
local png = '\137PNG\r\n\26\n' .. string.rep('x', 300)
local payload = vim.base64.encode(png)
local image = {
  key = 0x123456,
  chunks = { payload:sub(1, 100), payload:sub(101) },
  virtual = { c = 20, r = 8 },
}
local scope = image_cache.scope({ address = 't1', created_ms = 1 })
assert(scope ~= image_cache.scope({ address = 't1', created_ms = 2 }))
image_cache.save(scope, image)
local loaded = assert(image_cache.load(scope, image.key, 4096))
eq(20, loaded.virtual.c)
eq(8, loaded.virtual.r)
eq(png, vim.base64.decode(table.concat(loaded.chunks)))
assert(image_cache.load('not-' .. scope, image.key, 4096) == nil)

local files = vim.fn.glob(tmp .. '/cache/vimuxia/images/' .. scope .. '-*.vxi', false, true)
eq(1, #files)
local file = assert(io.open(files[1], 'wb'))
file:write('corrupt')
file:close()
assert(image_cache.load(scope, image.key, 4096) == nil)
eq({}, vim.fn.glob(files[1], false, true))

image_cache.save(scope, image)
image_cache.drop(scope, image.key)
assert(image_cache.load(scope, image.key, 4096) == nil)

local huge = {
  key = 0x123457,
  chunks = { vim.base64.encode('\137PNG\r\n\26\n' .. string.rep('x', 2 * 1024 * 1024)) },
  virtual = { c = 1, r = 1 },
}
image_cache.save(scope, huge)
assert(image_cache.load(scope, huge.key, 16 * 1024 * 1024) == nil)
image_cache.setup(1)

-- Initial frame fallback: buffered output and the loading overlay are released
-- after loading_timeout, with a compatibility warning.
local win = api.nvim_get_current_win()
local ns = api.nvim_get_namespaces()['vimuxia.graphics']
local old_notify, old_timeout = vim.notify, graphics.loading_timeout
local notices = {}
vim.notify = function(msg, level) notices[#notices + 1] = { msg, level } end
graphics.loading_timeout = 1000

local function has(buf, needle)
  for _, line in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if line:find(needle, 1, true) then return true end
  end
end
local function marks(buf)
  return #api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})
end
local function start(script)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_win_set_buf(win, buf)
  local job = assert(graphics.start(buf, { address = 'test', created_ms = 1 }, { '/bin/sh', '-c', script }))
  return buf, job
end

local buf = start([[printf '\030\033[3gpartial'; sleep 5]])
eq(1, marks(buf))
assert(vim.wait(3000, function() return has(buf, 'partial') and marks(buf) == 0 end),
  vim.inspect(api.nvim_buf_get_lines(buf, 0, -1, false)))
assert(notices[1] and notices[1][1]:find('incomplete initial frame', 1, true))
eq(vim.log.levels.WARN, notices[1][2])
api.nvim_buf_delete(buf, { force = true })

notices = {}
buf = start([[printf 'plain'; sleep 5]])
assert(vim.wait(3000, function() return has(buf, 'plain') and marks(buf) == 0 end),
  vim.inspect(api.nvim_buf_get_lines(buf, 0, -1, false)))
assert(notices[1] and notices[1][1]:find('did not send its initial frame', 1, true))
eq(vim.log.levels.WARN, notices[1][2])
api.nvim_buf_delete(buf, { force = true })

vim.notify, graphics.loading_timeout = old_notify, old_timeout
assert(#notices == 1)
vim.fn.delete(tmp, 'rf')
print('graphics: ok')
