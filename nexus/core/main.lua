-- Nexus Core: запускает код профиля этого компьютера.
-- Профиль берётся из /nexus/system/device.json ("profile"),
-- код профиля лежит в /profiles/<профиль>/main.lua.
local function readDevice()
  if not fs.exists("/nexus/system/device.json") then return {} end
  local h = fs.open("/nexus/system/device.json", "r")
  local data = textutils.unserializeJSON(h.readAll())
  h.close()
  return type(data) == "table" and data or {}
end

local device = readDevice()
local profile = tostring(device.profile or "generic")
print("Nexus Core | " .. tostring(device.name or "?") .. " | profile: " .. profile)

if not profile:match("^[%w_%-]+$") then
  print("Invalid profile name in device.json.")
  return
end

local entry = "/profiles/" .. profile .. "/main.lua"
if not fs.exists(entry) then
  print("Profile code is not installed: " .. entry)
  print("Run the installer again with --profile=" .. profile)
  return
end

-- Core already runs inside Lua. Load the profile directly instead of routing
-- through shell.run, which can fail to resolve absolute program paths on some
-- ComputerCraft shell setups.
local fn, loadErr = loadfile(entry)
if not fn then
  print("Cannot load profile program: " .. tostring(loadErr))
  return
end
local ok, runErr = pcall(fn)
if not ok then
  print("Profile program stopped with an error: " .. entry)
  print(tostring(runErr))
end
