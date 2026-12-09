-- Nexus command line: network, provisioning, enrollment and device management.
-- Usage: nexus <command> ...   (run `nexus help`)
local args = { ... }

local VALUE_OPTIONS = { drive = true, name = true, profile = true, timeout = true }

local COMMANDS = {
  ["network init"] = { options = { force = true }, max = 0 },
  ["network info"] = { options = {}, max = 0 },
  ["provisioning write"] = { options = { drive = true, force = true }, max = 0 },
  ["join"] = { options = { name = true, profile = true, drive = true, timeout = true, force = true }, max = 0 },
  ["server run"] = { options = {}, max = 0 },
  ["devices"] = { options = { active = true }, max = 0 },
  ["device info"] = { options = {}, max = 1 },
  ["device revoke"] = { options = { yes = true }, max = 1 },
  ["update"] = { options = { reboot = true }, max = 0 },
  ["peripherals"] = { options = {}, max = 0 },
  ["peripheral"] = { options = {}, max = 0 }
}

local HELP = {
  "Nexus commands:",
  "  nexus network init [--force]       create the network (Main Server)",
  "  nexus network info                 show network status (Main Server)",
  "  nexus provisioning write [--drive N] [--force]",
  "                                     write nexus-provision.json to a floppy",
  "  nexus server run                   serve device registration",
  "  nexus join [--name N] [--profile P] [--drive N] [--timeout S] [--force]",
  "                                     enroll this computer from a floppy",
  "  nexus devices [--active]           list registered devices",
  "  nexus device info <device_id>      show one device",
  "  nexus device revoke <device_id> [--yes]",
  "                                     revoke a device",
  "  nexus update [--reboot]            update Nexus and this computer's profile from GitHub",
  "  nexus peripherals                  browse attached peripherals and their actions"
}

local function show(lines)
  for _, line in ipairs(lines) do print(line) end
end

local function fail(message)
  printError(message)
end

-- Splits argv into a command key, positional arguments and options.
local function parse(argv)
  local words, positional, options = {}, {}, {}
  local i = 1
  while i <= #argv do
    local arg = argv[i]
    if arg:sub(1, 2) == "--" then
      local name, value = arg:match("^%-%-([%w%-]+)=(.*)$")
      if not name then name = arg:sub(3) end
      if VALUE_OPTIONS[name] and value == nil then
        i = i + 1
        value = argv[i]
        if value == nil then return nil, "Option --" .. name .. " needs a value." end
      end
      options[name] = value == nil and true or value
    else
      words[#words + 1] = arg
    end
    i = i + 1
  end

  local key
  if COMMANDS[words[1] or ""] then
    key = words[1]
    for index = 2, #words do positional[#positional + 1] = words[index] end
  elseif words[2] and COMMANDS[words[1] .. " " .. words[2]] then
    key = words[1] .. " " .. words[2]
    for index = 3, #words do positional[#positional + 1] = words[index] end
  else
    return nil, "Unknown command. Run `nexus help`."
  end

  local spec = COMMANDS[key]
  for name in pairs(options) do
    if not spec.options[name] then return nil, "Unknown option --" .. name .. " for `nexus " .. key .. "`." end
  end
  if #positional > spec.max then return nil, "Too many arguments for `nexus " .. key .. "`." end
  return key, positional, options
end

local function ask(prompt)
  write(prompt)
  return read() or ""
end

local function askYes(prompt)
  local answer = ask(prompt .. " (y/N) "):lower()
  return answer == "y" or answer == "yes"
end

local function load(name)
  return dofile("/nexus/provisioning/" .. name .. ".lua")
end

local handlers = {}

handlers["network init"] = function(_, options)
  local Server = load("server")
  local Common = load("common")
  local info, _, message = Server.initNetwork({
    force = options.force,
    confirm = function(phrase)
      print("This replaces the network key and invalidates every enrolled device.")
      print("The old files are archived under " .. Common.paths().archive .. ".")
      return ask("Type exactly '" .. phrase .. "' to continue: ") == phrase
    end
  })
  if not info then return fail(message) end
  print("Nexus network initialized.")
  print("Network ID:     " .. info.network_id)
  print("Main Server ID: " .. info.server_device_id)
  if info.archived then print("Previous configuration archived in " .. info.archived) end
  print("The network key is stored in " .. Common.paths().key .. " and is not displayed.")
  print("Next: insert a floppy disk and run `nexus provisioning write`.")
end

handlers["network info"] = function()
  local Server, Registry = load("server"), load("registry")
  local cfg, _, message = Server.loadConfig()
  if not cfg then return fail(message) end
  local Common = load("common")
  local list = Registry.list(Common.paths(), cfg.network_id) or {}
  local active = 0
  for _, record in ipairs(list) do
    if record.status == "active" then active = active + 1 end
  end
  print("Network ID:     " .. cfg.network_id)
  print("Main Server ID: " .. cfg.server_device_id)
  print("Created:        " .. Common.formatTime(cfg.created_at))
  print("Devices:        " .. active .. " active, " .. (#list - active) .. " revoked")
end

handlers["provisioning write"] = function(_, options)
  local Server = load("server")
  local info, _, message = Server.writeProvisioning({
    drive = options.drive,
    force = options.force,
    confirm = function(question)
      print(question)
      return askYes("Overwrite?")
    end
  })
  if not info then return fail(message) end
  print("Wrote " .. info.bytes .. " bytes to " .. info.path .. " (drive " .. info.drive .. ").")
  print("The disk now holds the network key. Keep it safe and use it only to enroll devices.")
end

handlers["server run"] = function()
  local Server = load("server")
  local ok, _, message = Server.run()
  if not ok then return fail(message) end
end

handlers["join"] = function(_, options)
  local Client = load("client")
  local timeout
  if options.timeout then
    timeout = tonumber(options.timeout)
    if not timeout or timeout < 1 or timeout > 120 then
      return fail("--timeout must be a number from 1 to 120 seconds.")
    end
  end
  print("Reading provisioning disk...")
  local info, _, message = Client.join({
    drive = options.drive,
    name = options.name,
    profile = options.profile,
    timeout = timeout,
    force = options.force,
    confirm = function(phrase, explanation)
      print(explanation)
      return ask("Type exactly '" .. phrase .. "' to continue: ") == phrase
    end
  })
  if not info then return fail(message) end
  print("Joined network " .. info.network_id .. ".")
  print("Device ID: " .. info.device_id .. "  Name: " .. info.name .. "  Profile: " .. info.profile)
  if info.previous_device_id then
    print("Previous device ID " .. info.previous_device_id
      .. " is still registered; revoke it on the Main Server if it is no longer used.")
  end
end

local function loadRegistry()
  local Server, Registry, Common = load("server"), load("registry"), load("common")
  local cfg, _, message = Server.loadConfig()
  if not cfg then return nil, message end
  return cfg, Registry, Common
end

handlers["devices"] = function(_, options)
  local cfg, Registry, Common = loadRegistry()
  if not cfg then return fail(Registry) end
  local list, _, message = Registry.list(Common.paths(), cfg.network_id)
  if not list then return fail(message) end
  local shown = 0
  print(string.format("%-16s %-7s %-5s %s", "DEVICE ID", "STATUS", "PC", "NAME [PROFILE]"))
  for _, record in ipairs(list) do
    if not options.active or record.status == "active" then
      shown = shown + 1
      print(string.format("%-16s %-7s #%-4s %s [%s]", record.device_id, record.status,
        tostring(record.computer_id), tostring(record.name), tostring(record.profile)))
    end
  end
  if shown == 0 then print("(no devices)") end
end

handlers["device info"] = function(positional)
  local deviceId = positional[1]
  if not deviceId then return fail("Usage: nexus device info <device_id>") end
  local cfg, Registry, Common = loadRegistry()
  if not cfg then return fail(Registry) end
  local record = Registry.get(Common.paths(), cfg.network_id, deviceId)
  if not record then return fail("Device not found: " .. deviceId) end
  print("Device ID:     " .. record.device_id)
  print("Name:          " .. tostring(record.name))
  print("Profile:       " .. tostring(record.profile))
  print("Status:        " .. tostring(record.status))
  print("Computer ID:   " .. tostring(record.computer_id))
  print("Registered:    " .. Common.formatTime(record.registered_at))
  if record.revoked_at then print("Revoked:       " .. Common.formatTime(record.revoked_at)) end
end

handlers["device revoke"] = function(positional, options)
  local deviceId = positional[1]
  if not deviceId then return fail("Usage: nexus device revoke <device_id> [--yes]") end
  local cfg, Registry, Common = loadRegistry()
  if not cfg then return fail(Registry) end
  local paths = Common.paths()
  local record = Registry.get(paths, cfg.network_id, deviceId)
  if not record then return fail("Device not found: " .. deviceId) end
  if record.status == "revoked" then
    print("Device " .. deviceId .. " is already revoked.")
    return
  end
  if not options.yes and not askYes("Revoke " .. deviceId .. " (" .. tostring(record.name) .. ")?") then
    print("Cancelled.")
    return
  end
  local revoked, _, message = Registry.revoke(paths, cfg.network_id, deviceId)
  if not revoked then return fail(message or "Revocation failed.") end
  print("Device " .. deviceId .. " revoked.")
  print("The Main Server now refuses its requests. All devices share one network key,")
  print("so full exclusion from the mesh needs key rotation (not implemented yet).")
end

handlers["update"] = function(_, options)
  local path = "/nexus/updater/update.lua"
  if not fs.exists(path) then return fail("The updater is not installed. Run the installer again.") end
  local ok, status = pcall(dofile, path)
  if not ok then return fail(tostring(status)) end
  if status == "failed" then return end   -- the updater already printed the reason
  if status == "updated" or status == nil then
    if options.reboot then
      print("Rebooting...")
      sleep(2)
      os.reboot()
    else
      print("Run `reboot` to apply the update (or use `nexus update --reboot`).")
    end
  end
end

handlers["peripherals"] = function()
  return dofile("/nexus/lib/peripherals.lua").run()
end
handlers["peripheral"] = handlers["peripherals"]

local function main()
  if #args == 0 or args[1] == "help" or args[1] == "--help" or args[1] == "-h" then
    return show(HELP)
  end
  local key, positional, options = parse(args)
  if not key then return fail(positional) end
  return handlers[key](positional, options)
end

main()
