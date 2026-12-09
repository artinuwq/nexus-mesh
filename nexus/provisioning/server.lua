-- Nexus Main Server: network initialization, provisioning floppy, registration.
-- The Main Server only enrolls and tracks devices. Normal device-to-device
-- traffic never passes through it.
local Common = dofile("/nexus/provisioning/common.lua")
local Registry = dofile("/nexus/provisioning/registry.lua")
local Floppy = dofile("/nexus/provisioning/floppy.lua")

local Server = {}

-- ------------------------------------------------------------ init ----

local function describeExisting(paths)
  local cfg = Common.readJson(paths.network)
  if cfg and type(cfg.network_id) == "string" then
    return "network " .. cfg.network_id .. ", role " .. tostring(cfg.role)
  end
  return nil
end

-- options: { paths, force, confirm = function(phrase) -> boolean }
-- Returns { network_id, server_device_id, archived? } | nil, code, message
function Server.initNetwork(options)
  options = options or {}
  local paths = options.paths or Common.paths()

  -- Undo steps, executed in reverse order if any later step fails.
  local undo = {}
  local function rollback()
    for i = #undo, 1, -1 do pcall(undo[i]) end
  end
  local function fail(code, message)
    rollback()
    return nil, code, message
  end
  local function created(path)
    undo[#undo + 1] = function() fs.delete(path) end
  end

  local archivedDir
  local existing = fs.exists(paths.network) or fs.exists(paths.key)
    or fs.exists(paths.registry)
  if existing then
    local info = describeExisting(paths)
    if not options.force then
      return nil, "already_initialized",
        "A Nexus network configuration already exists on this computer"
          .. (info and (" (" .. info .. ")") or "")
          .. ". Re-initializing would disconnect every enrolled device. "
          .. "Use `nexus network init --force` to replace it."
    end
    local oldConfig = Common.readJson(paths.network)
    local phrase = "RESET " .. ((oldConfig and oldConfig.network_id) or "NETWORK")
    if not (options.confirm and options.confirm(phrase) == true) then
      return nil, "cancelled", "Cancelled. The existing configuration was kept."
    end

    archivedDir = paths.archive .. "/" .. tostring(Common.now())
    if not pcall(fs.makeDir, archivedDir) then
      return nil, "archive_failed", "Cannot create archive directory " .. archivedDir
    end
    for _, path in ipairs({ paths.key, paths.network, paths.registry }) do
      if fs.exists(path) then
        local target = archivedDir .. "/" .. fs.getName(path)
        if not pcall(fs.move, path, target) then
          return fail("archive_failed", "Cannot archive " .. path)
        end
        undo[#undo + 1] = function() fs.move(target, path) end
      end
    end
  end

  -- Identity of this computer: keep a real device_id, replace the template one.
  local device, deviceErr = Common.readJson(paths.device)
  if not device and deviceErr ~= "missing" then
    return fail("device_config_invalid", "Cannot read " .. paths.device .. ": " .. deviceErr)
  end
  local previousDevice = Common.readFile(paths.device)
  device = device or {}
  local deviceChanged = false
  if Common.isPlaceholderId(device.device_id) then
    device.device_id = Common.newServerId()
    deviceChanged = true
  end
  if not Common.isValidId(device.device_id) then
    return fail("device_config_invalid", "device_id in " .. paths.device .. " is not valid.")
  end
  if device.name == nil then device.name = "main-server"; deviceChanged = true end
  if device.profile == nil then device.profile = "main-server"; deviceChanged = true end

  local key = Common.newKey()
  local networkId = Common.newNetworkId()
  local config = {
    config_format = Common.CONFIG_FORMAT,
    role = Common.ROLE_SERVER,
    network_id = networkId,
    server_device_id = device.device_id,
    created_at = Common.now(),
    key_check = Common.keyCheck(key)
  }

  local ok, err = Common.writeAtomic(paths.key, key)
  if not ok then return fail("write_failed", err) end
  created(paths.key)

  ok, err = Registry.create(paths, networkId)
  if not ok then return fail("write_failed", err) end
  created(paths.registry)

  if deviceChanged then
    ok, err = Common.writeJson(paths.device, device)
    if not ok then return fail("write_failed", err) end
    undo[#undo + 1] = function()
      if previousDevice then
        Common.writeAtomic(paths.device, previousDevice)
      else
        fs.delete(paths.device)
      end
    end
  end

  -- network.json is written last: its presence marks a completed initialization.
  ok, err = Common.writeJson(paths.network, config)
  if not ok then return fail("write_failed", err) end

  return { network_id = networkId, server_device_id = device.device_id, archived = archivedDir }
end

-- ----------------------------------------------------------- config ----

-- Validates the Main Server configuration on disk.
-- Returns config, key | nil, code, message
function Server.loadConfig(paths)
  paths = paths or Common.paths()
  local cfg, err = Common.readJson(paths.network)
  if not cfg then
    if err == "missing" then
      return nil, "not_initialized",
        "No Nexus network exists on this computer. Run `nexus network init` first."
    end
    return nil, "config_invalid", "Network configuration is unreadable: " .. err
  end
  if cfg.role ~= Common.ROLE_SERVER then
    return nil, "not_main_server", "This computer is not the Nexus Main Server."
  end
  if cfg.config_format ~= Common.CONFIG_FORMAT
    or not Common.isValidId(cfg.network_id)
    or not Common.isValidId(cfg.server_device_id)
    or type(cfg.key_check) ~= "string" then
    return nil, "config_invalid", "Network configuration is invalid."
  end
  local key = Common.readKey(paths.key)
  if not key then
    return nil, "key_missing", "The network key file is missing or too short."
  end
  if Common.keyCheck(key) ~= cfg.key_check then
    return nil, "key_mismatch", "The network key does not match the network configuration."
  end
  local device = Common.readJson(paths.device)
  if not device or device.device_id ~= cfg.server_device_id then
    return nil, "device_mismatch",
      "device_id in " .. paths.device .. " does not match the Main Server ID."
  end
  return cfg, key
end

-- ------------------------------------------------------- provisioning ----

-- options: { paths, drive, force, confirm = function(message) -> boolean }
-- Returns { drive, mount, path, bytes } | nil, code, message. The key is never returned.
function Server.writeProvisioning(options)
  options = options or {}
  local paths = options.paths or Common.paths()

  local cfg, key, message = Server.loadConfig(paths)
  if not cfg then return nil, key, message end

  local drives, issues = Floppy.scan()
  local drive, code, selectMessage = Floppy.select(drives, issues, options.drive)
  if not drive then return nil, code, selectMessage end

  local provision = {
    config_format = Common.CONFIG_FORMAT,
    protocol = Common.PROTOCOL,
    network_id = cfg.network_id,
    main_server_id = cfg.server_device_id,
    network_key = key,
    key_check = cfg.key_check,
    created_at = Common.now()
  }
  local ok, content = pcall(textutils.serializeJSON, provision)
  if not ok or type(content) ~= "string" then
    return nil, "encode_failed", "Cannot encode the provisioning file."
  end

  local target = fs.combine(drive.mount, Common.PROVISION_FILE)
  local overwrite = false
  if fs.exists(target) then
    local question = "The floppy disk in " .. drive.name .. " already contains "
      .. Common.PROVISION_FILE .. ". Overwriting replaces the stored network key."
    if not (options.force or (options.confirm and options.confirm(question) == true)) then
      return nil, "cancelled", "Cancelled. The existing file on the disk was kept."
    end
    overwrite = true
  end

  local result, writeCode, writeMessage = Floppy.write(
    drive, Common.PROVISION_FILE, content, { overwrite = overwrite })
  if not result then return nil, writeCode, writeMessage end
  return { drive = drive.name, mount = drive.mount, path = result.path, bytes = result.bytes }
end

-- ------------------------------------------------------ registration ----

local function validPayload(payload, message, senderComputerId, cfg)
  if type(payload) ~= "table" then return nil, "invalid_request" end
  if payload.config_format ~= Common.CONFIG_FORMAT then return nil, "unsupported_format" end
  if payload.network_id ~= cfg.network_id then return nil, "wrong_network" end
  if not Common.isValidId(payload.device_id) or payload.device_id ~= message.sender then
    return nil, "invalid_request"
  end
  if type(senderComputerId) ~= "number" then return nil, "invalid_request" end
  local name = Common.cleanLabel(payload.name)
  local profile = Common.cleanLabel(payload.profile)
  if not name or not profile then return nil, "invalid_request" end
  return { device_id = payload.device_id, name = name, profile = profile,
    computer_id = senderComputerId }
end

-- Installs the registration/status handlers and the authorizer on a Network
-- instance that has already been initialised and opened.
function Server.installHandlers(Network, cfg, paths, log)
  log = log or function() end

  Network.setAuthorizer(function(senderDeviceId, action)
    -- Registration must be possible before a device is known. The envelope is
    -- still authenticated with the shared network key.
    if action == Common.ACTION_REGISTER then return true end
    if action == Common.ACTION_STATUS then
      local record = Registry.get(paths, cfg.network_id, senderDeviceId)
      if not record then return false, "unknown_device" end
      if record.status ~= "active" then return false, "device_revoked" end
      return true
    end
    return false, "unauthorized"
  end)

  Network.on(Common.ACTION_REGISTER, function(payload, message, senderComputerId)
    local entry, code = validPayload(payload, message, senderComputerId, cfg)
    if not entry then
      log("registration rejected: " .. code)
      return nil, code
    end
    local record, state, detail = Registry.register(paths, cfg.network_id, entry)
    if not record then
      log("registration rejected for " .. tostring(entry.device_id) .. ": " .. tostring(state))
      return nil, state
    end
    if state == "created" then
      log("device registered: " .. record.device_id .. " (" .. record.name .. ")")
    end
    return {
      network_id = cfg.network_id,
      main_server_id = cfg.server_device_id,
      device_id = record.device_id,
      status = record.status,
      registered_at = record.registered_at,
      already_registered = state == "existing"
    }
  end)

  Network.on(Common.ACTION_STATUS, function(_, message)
    local record = Registry.get(paths, cfg.network_id, message.sender)
    if not record then return nil, "unknown_device" end
    return { network_id = cfg.network_id, device_id = record.device_id, status = record.status }
  end)
end

-- options: { paths, Network, modem, log }
function Server.run(options)
  options = options or {}
  local paths = options.paths or Common.paths()
  local log = options.log or print

  local cfg, key, message = Server.loadConfig(paths)
  if not cfg then return nil, key, message end

  local Network = options.Network or dofile(paths.networkModule)
  local device = Common.readJson(paths.device)
  local ok, initErr = Network.init(device, { key_path = paths.key })
  if not ok then return nil, "network_init_failed", tostring(initErr) end
  local opened, modemErr = Network.open(options.modem)
  if not opened then return nil, "no_modem", tostring(modemErr) end

  Server.installHandlers(Network, cfg, paths, log)
  log("Main Server " .. cfg.server_device_id .. " serving network " .. cfg.network_id
    .. ". Press Ctrl+T to stop.")
  Network.run()
  return true
end

return Server
