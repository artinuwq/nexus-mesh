-- Nexus device enrollment (`nexus join`).
-- Reads nexus-provision.json from a floppy disk, registers the new device with
-- the Main Server through the regular Nexus Network Service (HMAC-signed
-- request/response) and only then persists the local configuration.
local Common = dofile("/nexus/provisioning/common.lua")
local Floppy = dofile("/nexus/provisioning/floppy.lua")

local Client = {}

Client.DEFAULT_TIMEOUT = 15

local SERVER_ERRORS = {
  wrong_network = "The Main Server belongs to a different network than the floppy disk.",
  device_exists = "The Main Server already has this device ID registered by another computer.",
  device_revoked = "The Main Server has revoked this device ID.",
  registry_full = "The Main Server's device registry is full.",
  invalid_request = "The Main Server rejected the registration request as invalid.",
  unsupported_format = "The Main Server does not support this provisioning format.",
  unauthorized = "The Main Server does not accept registrations.",
  registry_write_failed = "The Main Server could not save the registration.",
  registry_corrupt = "The Main Server's device registry is damaged.",
  registry_mismatch = "The Main Server's device registry belongs to a different network.",
  no_handler = "The Main Server is not running the provisioning service."
}

local function readProvision(options)
  local drives, issues = Floppy.scan()
  local drive, code, message = Floppy.select(drives, issues, options.drive)
  if not drive then return nil, code, message end

  local file = fs.combine(drive.mount, Common.PROVISION_FILE)
  if not fs.exists(file) or fs.isDir(file) then
    return nil, "no_provision_file",
      "The floppy disk in " .. drive.name .. " has no " .. Common.PROVISION_FILE
        .. ". Create it on the Main Server with `nexus provisioning write`."
  end
  if fs.getSize(file) > Common.MAX_PROVISION_BYTES then
    return nil, "provision_file_too_large", Common.PROVISION_FILE .. " is unexpectedly large."
  end
  local raw, readErr = Common.readFile(file)
  if not raw then
    return nil, "read_failed", "Cannot read " .. Common.PROVISION_FILE .. ": " .. tostring(readErr)
  end
  local ok, data = pcall(textutils.unserializeJSON, raw)
  if not ok or type(data) ~= "table" then
    return nil, "invalid_provision_file",
      "Invalid provisioning file: it is not valid JSON."
  end
  local valid, reason = Common.validateProvision(data)
  if not valid then
    return nil, "invalid_provision_file", "Invalid provisioning file: " .. reason .. "."
  end
  return data, drive
end

local function snapshot(path)
  local content = Common.readFile(path)
  return content or false
end

local function restore(path, content)
  if content then Common.writeAtomic(path, content) else pcall(fs.delete, path) end
end

-- Registers with the Main Server. Returns data | nil, code, message
local function register(provision, device, options, paths)
  local Network = options.Network or dofile(paths.networkModule)
  local timeout = options.timeout or Client.DEFAULT_TIMEOUT

  local ok, err = Common.writeAtomic(paths.pendingKey, provision.network_key)
  if not ok then return nil, "write_failed", err end

  local function cleanup()
    if fs.exists(paths.pendingKey) then pcall(fs.delete, paths.pendingKey) end
  end

  local initOk, initResult, initErr = pcall(Network.init, device, { key_path = paths.pendingKey })
  if not initOk or initResult ~= true then
    cleanup()
    return nil, "network_init_failed",
      "Cannot start the Network Service: " .. tostring(initOk and initErr or initResult)
  end
  local opened, modemErr = Network.open(options.modem)
  if not opened then
    cleanup()
    return nil, "no_modem", "No usable modem: " .. tostring(modemErr)
  end

  local serverId = provision.main_server_id
  local result = {}
  local function application()
    local deadline = os.clock() + timeout
    Network.discover()
    while not Network.getPeer(serverId) do
      if os.clock() >= deadline then
        result.code = "server_unreachable"
        return
      end
      os.sleep(1)
      Network.discover()
    end

    local finished = false
    local requestId, requestErr = Network.request(serverId, Common.ACTION_REGISTER, {
      config_format = Common.CONFIG_FORMAT,
      network_id = provision.network_id,
      device_id = device.device_id,
      name = device.name,
      profile = device.profile
    }, function(data, responseError)
      result.data, result.code = data, responseError
      finished = true
    end, 8)
    if not requestId then
      result.code, result.detail = "send_failed", requestErr
      return
    end
    while not finished do os.sleep(0.1) end
  end

  local runOk, runErr = pcall(parallel.waitForAny, Network.run, application)
  cleanup()
  if not runOk then
    return nil, "network_error", "Network Service error: " .. tostring(runErr)
  end

  if result.code == "server_unreachable" then
    return nil, "server_unreachable", "Main Server " .. serverId
      .. " did not answer within " .. timeout .. " s. Check that `nexus server run` is "
      .. "active on it and that both computers have modems in range."
  elseif result.code == "timeout" then
    return nil, "server_no_response", "Main Server " .. serverId
      .. " was found but did not answer the registration request."
  elseif result.code == "send_failed" then
    return nil, "send_failed", "Cannot send the registration request: " .. tostring(result.detail)
  elseif result.code then
    return nil, tostring(result.code),
      SERVER_ERRORS[result.code] or ("Registration refused by the Main Server: " .. tostring(result.code))
  end

  local data = result.data
  if type(data) ~= "table" or data.device_id ~= device.device_id
    or data.network_id ~= provision.network_id then
    return nil, "bad_response", "The Main Server sent an unexpected registration response."
  end
  return data
end

-- options: { paths, drive, name, profile, timeout, force, modem, Network,
--            confirm = function(phrase, explanation) -> boolean }
-- Returns { device_id, name, profile, network_id, main_server_id,
--           already_registered, previous_device_id } | nil, code, message
function Client.join(options)
  options = options or {}
  local paths = options.paths or Common.paths()

  -- readProvision returns data, drive  |  nil, code, message
  local provision, readCode, readMessage = readProvision(options)
  if not provision then return nil, readCode, readMessage end

  -- Existing state on this computer.
  local netConfig, netErr = Common.readJson(paths.network)
  if not netConfig and netErr ~= "missing" then
    return nil, "config_invalid", "Existing network configuration is unreadable: " .. netErr
  end
  if netConfig and netConfig.role == Common.ROLE_SERVER then
    return nil, "is_main_server",
      "This computer is the Main Server and cannot join as a device."
  end
  local oldDevice = Common.readJson(paths.device)
  local hasIdentity = oldDevice ~= nil and not Common.isPlaceholderId(oldDevice.device_id)
  local previousDeviceId = hasIdentity and oldDevice.device_id or nil

  if netConfig or hasIdentity or fs.exists(paths.key) then
    if not options.force then
      return nil, "already_configured",
        "This computer already has a Nexus identity or network key. "
          .. "Use `nexus join --force` to replace it."
    end
    local explanation = "Joining replaces this computer's current device ID and network key."
    if not (options.confirm and options.confirm("REJOIN", explanation) == true) then
      return nil, "cancelled", "Cancelled. The existing configuration was kept."
    end
  end

  -- Explicit --name/--profile must be valid; inherited values fall back silently.
  local name, profile
  if options.name ~= nil then
    local nameErr
    name, nameErr = Common.cleanLabel(options.name)
    if not name then return nil, "invalid_name", "Device name " .. nameErr .. "." end
  else
    local inherited = oldDevice and oldDevice.name ~= "cc-device" and oldDevice.name or nil
    name = Common.cleanLabel(inherited or os.getComputerLabel())
      or ("cc-" .. os.getComputerID())
  end
  if options.profile ~= nil then
    local profileErr
    profile, profileErr = Common.cleanLabel(options.profile)
    if not profile then return nil, "invalid_profile", "Profile " .. profileErr .. "." end
  else
    profile = Common.cleanLabel(oldDevice and oldDevice.profile) or "generic"
  end

  local device = { device_id = Common.newDeviceId(), name = name, profile = profile }

  local data, code, message = register(provision, device, options, paths)
  if not data then return nil, code, message end

  -- Persist locally. Roll back and report if anything fails: the server already
  -- knows this device ID at this point.
  local before = {
    key = snapshot(paths.key),
    device = snapshot(paths.device),
    network = snapshot(paths.network)
  }
  local function failLocal(err)
    restore(paths.network, before.network)
    restore(paths.device, before.device)
    restore(paths.key, before.key)
    return nil, "persist_failed", "Registered on the Main Server but saving locally failed: "
      .. tostring(err) .. ". Revoke " .. device.device_id
      .. " on the Main Server (`nexus device revoke " .. device.device_id .. "`) and retry."
  end

  local stored = oldDevice or {}
  stored.device_id, stored.name, stored.profile = device.device_id, device.name, device.profile

  local ok, err = Common.writeAtomic(paths.key, provision.network_key)
  if not ok then return failLocal(err) end
  ok, err = Common.writeJson(paths.device, stored)
  if not ok then return failLocal(err) end
  -- network.json last: its presence marks a completed join.
  ok, err = Common.writeJson(paths.network, {
    config_format = Common.CONFIG_FORMAT,
    role = Common.ROLE_DEVICE,
    network_id = provision.network_id,
    main_server_id = provision.main_server_id,
    device_id = device.device_id,
    key_check = provision.key_check,
    joined_at = Common.now()
  })
  if not ok then return failLocal(err) end

  return {
    device_id = device.device_id,
    name = device.name,
    profile = device.profile,
    network_id = provision.network_id,
    main_server_id = provision.main_server_id,
    already_registered = data.already_registered == true,
    previous_device_id = previousDeviceId
  }
end

return Client
