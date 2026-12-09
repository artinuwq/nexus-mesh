-- Nexus device registry (Main Server side).
-- The registry is read from disk on every call (no in-memory cache), so the
-- `nexus device ...` commands and a running `nexus server run` always agree.
local Common = dofile("/nexus/provisioning/common.lua")

local Registry = {}
Registry.FORMAT = 1
Registry.MAX_DEVICES = 200

local function empty(networkId)
  return { registry_format = Registry.FORMAT, network_id = networkId, devices = {} }
end

function Registry.create(paths, networkId)
  return Common.writeJson(paths.registry, empty(networkId))
end

function Registry.load(paths, networkId)
  local data, err = Common.readJson(paths.registry)
  if not data then
    if err == "missing" then return empty(networkId) end
    return nil, "registry_corrupt", err
  end
  if data.registry_format ~= Registry.FORMAT then
    return nil, "registry_corrupt", "unsupported device registry format"
  end
  if networkId and data.network_id ~= networkId then
    return nil, "registry_mismatch", "the device registry belongs to a different network"
  end
  if type(data.devices) ~= "table" then data.devices = {} end
  return data
end

local function copy(record)
  local result = {}
  for key, value in pairs(record) do result[key] = value end
  return result
end

function Registry.get(paths, networkId, deviceId)
  local data = Registry.load(paths, networkId)
  if not data or type(deviceId) ~= "string" then return nil end
  local record = data.devices[deviceId]
  if record then return copy(record) end
  return nil
end

function Registry.list(paths, networkId)
  local data, code, err = Registry.load(paths, networkId)
  if not data then return nil, code, err end
  local result = {}
  for _, record in pairs(data.devices) do result[#result + 1] = copy(record) end
  table.sort(result, function(a, b)
    if (a.registered_at or 0) ~= (b.registered_at or 0) then
      return (a.registered_at or 0) < (b.registered_at or 0)
    end
    return a.device_id < b.device_id
  end)
  return result
end

-- entry: { device_id, name, profile, computer_id }
-- Returns record, "created" | "existing"   or   nil, code, message
function Registry.register(paths, networkId, entry)
  local data, code, err = Registry.load(paths, networkId)
  if not data then return nil, code, err end

  local existing = data.devices[entry.device_id]
  if existing then
    if existing.status ~= "active" then
      return nil, "device_revoked", "this device ID has been revoked"
    end
    if existing.computer_id == entry.computer_id then
      return copy(existing), "existing"
    end
    return nil, "device_exists", "this device ID is already registered by another computer"
  end

  local count = 0
  for _ in pairs(data.devices) do count = count + 1 end
  if count >= Registry.MAX_DEVICES then
    return nil, "registry_full", "the device registry is full"
  end

  local record = {
    device_id = entry.device_id,
    name = entry.name,
    profile = entry.profile,
    computer_id = entry.computer_id,
    status = "active",
    registered_at = Common.now()
  }
  data.devices[record.device_id] = record
  local ok, writeErr = Common.writeJson(paths.registry, data)
  if not ok then return nil, "registry_write_failed", writeErr end
  return copy(record), "created"
end

-- Returns record, "revoked" | "already_revoked"   or   nil, code, message
function Registry.revoke(paths, networkId, deviceId)
  local data, code, err = Registry.load(paths, networkId)
  if not data then return nil, code, err end
  local record = data.devices[deviceId]
  if not record then return nil, "not_found", "device not found: " .. tostring(deviceId) end
  if record.status == "revoked" then return copy(record), "already_revoked" end

  record.status = "revoked"
  record.revoked_at = Common.now()
  local ok, writeErr = Common.writeJson(paths.registry, data)
  if not ok then return nil, "registry_write_failed", writeErr end
  return copy(record), "revoked"
end

function Registry.isActive(paths, networkId, deviceId)
  local record = Registry.get(paths, networkId, deviceId)
  return record ~= nil and record.status == "active"
end

return Registry
