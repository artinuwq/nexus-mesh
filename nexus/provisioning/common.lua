-- Nexus provisioning: shared constants, validation and safe file helpers.
-- Error convention used across the provisioning modules:
--   return nil, "<stable_code>", "<human readable message>"
-- Messages never contain the network key.
local SHA256 = dofile("/nexus/updater/sha256.lua")
local Random = dofile("/nexus/security/random.lua")

local Common = {}

Common.CONFIG_FORMAT = 1
Common.PROTOCOL = "nexus.v1" -- must match Network.PROTOCOL
Common.PROVISION_FILE = "nexus-provision.json"
Common.MAX_PROVISION_BYTES = 4096
Common.ROLE_SERVER = "main-server"
Common.ROLE_DEVICE = "device"
Common.ACTION_REGISTER = "provisioning.register"
Common.ACTION_STATUS = "provisioning.status"

function Common.paths(base)
  base = base or "/nexus/system"
  return {
    base = base,
    key = base .. "/network.key",
    pendingKey = base .. "/network.key.pending",
    device = base .. "/device.json",
    network = base .. "/network.json",
    registry = base .. "/devices.json",
    archive = base .. "/archive",
    networkModule = "/nexus/network/network.lua"
  }
end

function Common.now()
  return os.epoch("utc")
end

function Common.formatTime(ms)
  if type(ms) ~= "number" then return "-" end
  local ok, text = pcall(os.date, "%Y-%m-%d %H:%M:%S", math.floor(ms / 1000))
  if ok and type(text) == "string" then return text .. " UTC" end
  return tostring(ms)
end

-- ---------------------------------------------------------------- files ----

function Common.readFile(path)
  if not fs.exists(path) or fs.isDir(path) then return nil, "missing" end
  local ok, handle = pcall(fs.open, path, "r")
  if not ok or not handle then return nil, "cannot open " .. path end
  local readOk, data = pcall(handle.readAll)
  pcall(handle.close)
  if not readOk then return nil, "cannot read " .. path end
  return data or ""
end

-- Restores `path` from the backup left by an interrupted writeAtomic().
function Common.recover(path)
  if not fs.exists(path) and fs.exists(path .. ".old") then
    pcall(fs.move, path .. ".old", path)
  end
end

-- Returns table | nil, "missing" | nil, "<reason>"
function Common.readJson(path)
  Common.recover(path)
  local data, err = Common.readFile(path)
  if not data then return nil, err end
  local ok, value = pcall(textutils.unserializeJSON, data)
  if not ok or type(value) ~= "table" then
    return nil, "invalid JSON in " .. path
  end
  return value
end

-- Write-to-temp, verify, then swap. A crash leaves either the old file, the new
-- file, or `<path>.old` (restored by Common.recover on the next read).
function Common.writeAtomic(path, content)
  local dir = fs.getDir(path)
  if dir ~= "" and not fs.exists(dir) then
    local ok = pcall(fs.makeDir, dir)
    if not ok then return nil, "cannot create directory " .. dir end
  end

  local tmp, old = path .. ".tmp", path .. ".old"
  if fs.exists(tmp) then pcall(fs.delete, tmp) end

  local ok, err = pcall(function()
    local handle = fs.open(tmp, "w")
    if not handle then error("cannot open " .. tmp, 0) end
    local writeOk, writeErr = pcall(handle.write, content)
    local closeOk, closeErr = pcall(handle.close)
    if not writeOk then error(tostring(writeErr), 0) end
    if not closeOk then error(tostring(closeErr), 0) end
  end)
  if not ok then
    pcall(fs.delete, tmp)
    return nil, "write failed for " .. path .. ": " .. tostring(err)
  end

  if Common.readFile(tmp) ~= content then
    pcall(fs.delete, tmp)
    return nil, "write verification failed for " .. path
  end

  local hadOld = fs.exists(path)
  if hadOld then
    if fs.exists(old) then pcall(fs.delete, old) end
    if not pcall(fs.move, path, old) then
      pcall(fs.delete, tmp)
      return nil, "cannot replace " .. path
    end
  end
  if not pcall(fs.move, tmp, path) then
    if hadOld then pcall(fs.move, old, path) end
    pcall(fs.delete, tmp)
    return nil, "cannot replace " .. path
  end
  if hadOld then pcall(fs.delete, old) end
  return true
end

function Common.writeJson(path, value)
  local ok, encoded = pcall(textutils.serializeJSON, value)
  if not ok or type(encoded) ~= "string" then
    return nil, "cannot encode JSON for " .. path
  end
  return Common.writeAtomic(path, encoded)
end

-- --------------------------------------------------------- identifiers ----

function Common.isValidId(value)
  return type(value) == "string" and #value >= 3 and #value <= 64
    and value:match("^[%w][%w%-_%.]*$") ~= nil
end

function Common.isPlaceholderId(value)
  return type(value) ~= "string" or value == "" or value:find("CHANGE%-ME") ~= nil
end

-- Display names and profile names: 1-32 printable characters.
function Common.cleanLabel(value, fallback)
  if value == nil then value = fallback end
  if type(value) ~= "string" then return nil, "must be text" end
  value = value:gsub("^%s+", ""):gsub("%s+$", "")
  if value == "" or #value > 32 then return nil, "must be 1-32 characters" end
  if not value:match("^[%w][%w _%.%-]*$") then
    return nil, "may contain only letters, digits, space, '.', '_' and '-'"
  end
  return value
end

function Common.newNetworkId() return "net-" .. Random.hex(8) end
function Common.newDeviceId() return "dev-" .. Random.hex(6) end
function Common.newServerId() return "srv-" .. Random.hex(4) end
function Common.newKey() return Random.hex(32) end

-- Short check value used to detect a corrupted or truncated key. It is derived
-- from the key through SHA-256 and does not allow recovering it.
function Common.keyCheck(key)
  return SHA256.digest("nexus-key-check:" .. key):sub(1, 16)
end

function Common.isValidKey(key)
  return type(key) == "string" and #key == 64 and key:match("^%x+$") ~= nil
end

-- Reads the shared key file; returns the trimmed key or nil.
function Common.readKey(path)
  local raw = Common.readFile(path)
  if not raw then return nil end
  raw = raw:gsub("%s+$", "")
  if #raw < 32 then return nil end
  return raw
end

-- Validates the content of nexus-provision.json. Error text never echoes values.
function Common.validateProvision(data)
  if type(data) ~= "table" then return nil, "the file is not a JSON object" end
  local format = data.config_format
  if type(format) ~= "number" or format % 1 ~= 0 then
    return nil, "config_format is missing or invalid"
  end
  if format ~= Common.CONFIG_FORMAT then
    return nil, "unsupported config_format " .. tostring(format)
      .. " (this Nexus supports " .. Common.CONFIG_FORMAT .. ")"
  end
  if data.protocol ~= Common.PROTOCOL then
    return nil, "unsupported network protocol"
  end
  if not Common.isValidId(data.network_id) then
    return nil, "network_id is missing or invalid"
  end
  if not Common.isValidId(data.main_server_id) then
    return nil, "main_server_id is missing or invalid"
  end
  if not Common.isValidKey(data.network_key) then
    return nil, "network_key is missing or malformed"
  end
  if data.key_check ~= Common.keyCheck(data.network_key) then
    return nil, "network_key failed its integrity check (file corrupted?)"
  end
  return true
end

return Common
