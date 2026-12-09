-- Nexus entropy helper.
-- CC:Tweaked has no operating-system CSPRNG, so this module mixes every
-- independent source it can reach (clocks, computer identity, math.random,
-- object addresses and scheduler timing jitter) through SHA-256 and expands the
-- result in counter mode. Each call also feeds the previous output back in, so
-- consecutive calls never repeat. Treat the output as "good in-game randomness":
-- suitable for a Minecraft network key, not for protecting real-world secrets.
local SHA256 = dofile("/nexus/updater/sha256.lua")

local Random = {}
local chain = ""

local function safe(fn, ...)
  local ok, value = pcall(fn, ...)
  if ok then return tostring(value) end
  return "?"
end

local function gather(extra, jitter)
  local parts = { "nexus-rng-v1", chain }
  local function sample()
    parts[#parts + 1] = safe(os.epoch, "utc")
    parts[#parts + 1] = safe(os.epoch, "ingame")
    parts[#parts + 1] = safe(os.clock)
  end
  sample()
  parts[#parts + 1] = safe(os.getComputerID)
  parts[#parts + 1] = safe(os.getComputerLabel)
  parts[#parts + 1] = safe(os.day)
  parts[#parts + 1] = safe(os.time)
  parts[#parts + 1] = tostring({})
  parts[#parts + 1] = tostring(function() end)
  for _ = 1, 32 do
    parts[#parts + 1] = tostring(math.random(0, 2147483647))
  end
  if extra ~= nil then parts[#parts + 1] = tostring(extra) end
  if jitter and type(sleep) == "function" then
    for _ = 1, 4 do
      sleep(0)
      sample()
    end
  end
  return table.concat(parts, "|")
end

-- Returns `bytes` random bytes as a lowercase hex string (2 * bytes characters).
-- options.extra: optional additional entropy string; options.jitter = false
-- skips the short yield-based timing sample.
function Random.hex(bytes, options)
  options = options or {}
  assert(type(bytes) == "number" and bytes >= 1 and bytes <= 1024 and bytes % 1 == 0,
    "invalid byte count")
  local jitter = options.jitter
  if jitter == nil then jitter = true end

  local state = SHA256.digest(gather(options.extra, jitter))
  chain = SHA256.digest(chain .. state)

  local out, length, block = {}, 0, 0
  while length < bytes * 2 do
    block = block + 1
    local digest = SHA256.digest(state .. "|" .. block)
    out[#out + 1] = digest
    length = length + #digest
  end
  return table.concat(out):sub(1, bytes * 2)
end

return Random
