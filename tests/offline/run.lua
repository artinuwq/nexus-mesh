-- Offline end-to-end tests for Nexus provisioning (simulated CC:Tweaked).
--   lua tests/offline/run.lua           (Lua 5.2, or 5.3 built with bit32)
-- See docs/PROVISIONING.md. These tests do not replace a test in Minecraft.
local ROOT = NEXUS_ROOT or ((arg and arg[0] or ""):match("^(.*)/tests/offline/[^/]*$")) or "."
package.path = ROOT .. "/tests/offline/?.lua;" .. package.path
local Sim = require("cc_sim")

local FILES = {
  "startup.lua",
  "nexus/core/main.lua",
  "nexus/network/network.lua",
  "nexus/security/hmac.lua",
  "nexus/security/random.lua",
  "nexus/updater/sha256.lua",
  "nexus/system/device.json",
  "nexus/provisioning/common.lua",
  "nexus/provisioning/registry.lua",
  "nexus/provisioning/floppy.lua",
  "nexus/provisioning/server.lua",
  "nexus/provisioning/client.lua",
  "nexus/bin/nexus.lua",
  "tests/crypto_selftest.lua",
  "tests/provisioning_selftest.lua"
}

-- ------------------------------------------------------------ harness ----

local failures, passed = {}, 0
local TRANSCRIPT = {}

local function fail(msg) error(msg, 3) end
local function ok(cond, msg) if not cond then fail("assertion failed: " .. msg) end end
local function eq(a, b, msg)
  if a ~= b then fail(string.format("%s: expected %s, got %s", msg, tostring(b), tostring(a))) end
end
local function has(text, needle, msg)
  if not text:find(needle, 1, true) then fail((msg or "output") .. " should contain '" .. needle .. "' but was:\n" .. text) end
end
local function lacks(text, needle, msg)
  if text:find(needle, 1, true) then fail((msg or "output") .. " must not contain '" .. needle .. "'") end
end

local function test(name, fn)
  local good, err = pcall(fn)
  if good then
    passed = passed + 1
    print("  ok   " .. name)
  else
    failures[#failures + 1] = name .. "\n       " .. tostring(err):gsub("\n", "\n       ")
    print("  FAIL " .. name)
  end
end

local function newWorld(options)
  options = options or {}
  local sim = Sim.new()
  local w = { sim = sim }
  local function machine(id, label)
    local c = sim:newComputer(id, { label = label })
    for _, f in ipairs(FILES) do sim:installHostFile(c, ROOT .. "/" .. f, "/" .. f) end
    sim:addModem(c, "top")
    sim:addDrive(c, "drive_0")
    return c
  end
  w.server = machine(1, "main")
  w.client = machine(2, "farm")
  w.client2 = machine(3, nil)

  function w.nexus(c, inputs, ...)
    c.inputs = inputs or {}
    sim:clearText(c)
    sim:runToEnd(c, "/nexus/bin/nexus.lua", ...)
    local text = sim:text(c)
    TRANSCRIPT[#TRANSCRIPT + 1] = text
    return text
  end
  function w.json(c, path)
    local raw = sim:readFile(c, path)
    return raw and c.env.textutils.unserializeJSON(raw)
  end
  function w.startServer()
    w.serverTask = sim:runProgram(w.server, "/nexus/bin/nexus.lua", "server", "run")
    sim:run(function() return false end, 2)
  end
  function w.stopServer()
    if w.serverTask then sim:kill(w.serverTask); w.serverTask = nil end
  end
  function w.settle(seconds) sim:run(function() return false end, seconds or 1) end
  function w.key(c) return sim:readFile(c, "/nexus/system/network.key") end
  function w.initServer()
    return w.nexus(w.server, {}, "network", "init")
  end
  function w.floppy()
    local disk = Sim.newDisk({})
    sim:insertDisk(w.server, "drive_0", disk)
    return disk
  end
  function w.moveFloppy(from, to)
    local disk = sim:ejectDisk(from, "drive_0")
    sim:insertDisk(to, "drive_0", disk)
    return disk
  end
  -- Sends one signed request from `c` using the Network Service directly.
  function w.rawRequest(c, deviceCfg, serverId, action, payload)
    local result = {}
    local code = [[
      local deviceCfg, serverId, action, payload, result = ...
      local Network = dofile("/nexus/network/network.lua")
      assert(Network.init(deviceCfg, { key_path = "/nexus/system/network.key" }))
      assert(Network.open())
      local function app()
        Network.discover()
        local tries = 0
        while not Network.getPeer(serverId) and tries < 20 do
          sleep(0.5); Network.discover(); tries = tries + 1
        end
        local done = false
        local id, err = Network.request(serverId, action, payload, function(data, e)
          result.data, result.err, done = data, e, true
        end, 5)
        if not id then result.err = "send:" .. tostring(err); return end
        while not done do sleep(0.1) end
      end
      parallel.waitForAny(Network.run, app)
    ]]
    local fn = assert(load(code, "=raw", "t", c.env))
    local task = sim:spawn(c, fn, deviceCfg, serverId, action, payload, result)
    sim:run(function() return task.done end, 60)
    assert(task.ok, task.err)
    return result
  end
  return w
end

-- A provisioned world: network initialised, floppy written and in the client.
local function provisionedWorld()
  local w = newWorld()
  w.initServer()
  w.floppy()
  w.nexus(w.server, {}, "provisioning", "write")
  w.moveFloppy(w.server, w.client)
  w.startServer()
  return w
end

-- --------------------------------------------------------------- tests ----

print("Nexus provisioning offline tests")

test("existing crypto self-test passes in the simulator", function()
  local w = newWorld()
  w.sim:runToEnd(w.server, "/tests/crypto_selftest.lua")
  has(w.sim:text(w.server), "Nexus crypto self-test: PASS")
end)

test("provisioning self-test passes in the simulator", function()
  local w = newWorld()
  w.sim:runToEnd(w.server, "/tests/provisioning_selftest.lua")
  has(w.sim:text(w.server), "Nexus provisioning self-test: PASS")
end)

test("startup.lua exposes /nexus/bin once and still starts the core", function()
  local w = newWorld()
  w.sim:runToEnd(w.server, "/startup.lua")
  has(w.server.shellPath, "/nexus/bin")
  w.sim:runToEnd(w.server, "/startup.lua")
  local _, count = w.server.shellPath:gsub("/nexus/bin", "")
  eq(count, 1, "path entries")
  eq(w.server.shellRuns[1][2], "/nexus/core/main.lua", "core launched")
end)

test("network init creates id, key, registry and server identity", function()
  local w = newWorld()
  local out = w.initServer()
  has(out, "Nexus network initialized.")
  local key = w.key(w.server)
  ok(key:match("^%x+$") and #key == 64, "256-bit hex key")
  local cfg = w.json(w.server, "/nexus/system/network.json")
  eq(cfg.role, "main-server", "role")
  ok(cfg.network_id:match("^net%-%x+$"), "network id")
  local device = w.json(w.server, "/nexus/system/device.json")
  ok(device.device_id:match("^srv%-%x+$"), "template device id replaced")
  eq(cfg.server_device_id, device.device_id, "server id recorded")
  eq(device.name, "cc-device", "existing device name kept")
  lacks(out, key, "console output")
  ok(w.sim:readFile(w.server, "/nexus/system/devices.json"), "registry created")
end)

test("network init refuses to re-initialise and keeps everything", function()
  local w = newWorld()
  w.initServer()
  local key, cfg = w.key(w.server), w.sim:readFile(w.server, "/nexus/system/network.json")
  local out = w.nexus(w.server, {}, "network", "init")
  has(out, "already exists")
  eq(w.key(w.server), key, "key unchanged")
  eq(w.sim:readFile(w.server, "/nexus/system/network.json"), cfg, "config unchanged")
end)

test("network init --force needs the typed phrase, archives old files", function()
  local w = newWorld()
  w.initServer()
  local key = w.key(w.server)
  local netId = w.json(w.server, "/nexus/system/network.json").network_id
  local out = w.nexus(w.server, { "yes" }, "network", "init", "--force")
  has(out, "Cancelled")
  eq(w.key(w.server), key, "key unchanged after wrong phrase")
  out = w.nexus(w.server, { "RESET " .. netId }, "network", "init", "--force")
  has(out, "initialized")
  ok(w.key(w.server) ~= key, "new key")
  lacks(out, key, "console output"); lacks(out, w.key(w.server), "console output")
  local archive = w.server.env.fs.list("/nexus/system/archive")
  eq(#archive, 1, "one archive")
  eq(w.sim:readFile(w.server, "/nexus/system/archive/" .. archive[1] .. "/network.key"), key, "old key archived")
end)

test("network init does not clobber a manually provisioned key", function()
  local w = newWorld()
  w.sim:writeFile(w.server, "/nexus/system/network.key", string.rep("ab", 32))
  local out = w.nexus(w.server, {}, "network", "init")
  has(out, "already exists")
  eq(w.key(w.server), string.rep("ab", 32), "manual key untouched")
end)

test("provisioning write: no drive / no disk / music disc", function()
  local w = newWorld()
  w.initServer()
  w.server.peripherals["drive_0"] = nil
  has(w.nexus(w.server, {}, "provisioning", "write"), "No disk drive found")
  w.sim:addDrive(w.server, "drive_0")
  has(w.nexus(w.server, {}, "provisioning", "write"), "no disk inserted")
  w.sim:insertDisk(w.server, "drive_0", Sim.newDisk({ kind = "music" }))
  has(w.nexus(w.server, {}, "provisioning", "write"), "not a floppy disk")
end)

test("provisioning write needs an initialised network", function()
  local w = newWorld()
  w.floppy()
  has(w.nexus(w.server, {}, "provisioning", "write"), "nexus network init")
end)

test("provisioning write stores the full record and hides the key", function()
  local w = newWorld()
  w.initServer(); w.floppy()
  local out = w.nexus(w.server, {}, "provisioning", "write")
  has(out, "nexus-provision.json")
  lacks(out, w.key(w.server), "console output")
  local file = w.json(w.server, "/disk/nexus-provision.json")
  local cfg = w.json(w.server, "/nexus/system/network.json")
  eq(file.config_format, 1, "format"); eq(file.protocol, "nexus.v1", "protocol")
  eq(file.network_id, cfg.network_id, "network id")
  eq(file.main_server_id, cfg.server_device_id, "server id")
  eq(file.network_key, w.key(w.server), "key")
end)

test("provisioning write follows the dynamic mount path (not /disk)", function()
  local w = newWorld()
  w.initServer()
  w.sim:addDrive(w.server, "drive_1", "disk3")
  w.server.peripherals["drive_0"] = nil
  w.sim:insertDisk(w.server, "drive_1", Sim.newDisk({}))
  has(w.nexus(w.server, {}, "provisioning", "write"), "disk3/nexus-provision.json")
  ok(w.server.env.fs.exists("/disk3/nexus-provision.json"), "file at mount path")
  ok(not w.server.env.fs.exists("/disk"), "no /disk")
end)

test("provisioning write: two disks need --drive", function()
  local w = newWorld()
  w.initServer()
  w.sim:addDrive(w.server, "drive_1")
  w.sim:insertDisk(w.server, "drive_0", Sim.newDisk({}))
  w.sim:insertDisk(w.server, "drive_1", Sim.newDisk({}))
  local out = w.nexus(w.server, {}, "provisioning", "write")
  has(out, "--drive")
  has(w.nexus(w.server, {}, "provisioning", "write", "--drive", "drive_1"), "drive drive_1")
  ok(w.server.env.fs.exists("/disk2/nexus-provision.json"), "second disk written")
  ok(not w.server.env.fs.exists("/disk/nexus-provision.json"), "first disk untouched")
end)

test("provisioning write: full and read-only disks", function()
  local w = newWorld()
  w.initServer()
  w.sim:insertDisk(w.server, "drive_0", Sim.newDisk({ capacity = 200 }))
  has(w.nexus(w.server, {}, "provisioning", "write"), "Not enough free space")
  ok(not w.server.env.fs.exists("/disk/nexus-provision.json"), "no partial file")
  w.sim:ejectDisk(w.server, "drive_0")
  w.sim:insertDisk(w.server, "drive_0", Sim.newDisk({ readOnly = true }))
  has(w.nexus(w.server, {}, "provisioning", "write"), "read-only")
end)

test("provisioning write: disk fills during write is cleaned up", function()
  local w = newWorld()
  w.initServer()
  -- Enough reported space for the check, but the store rejects the write.
  local disk = Sim.newDisk({ capacity = 100000 })
  w.sim:insertDisk(w.server, "drive_0", disk)
  local realFree = disk.store.free
  disk.store.free = function() return 100000 end
  disk.store.capacity = 50
  local out = w.nexus(w.server, {}, "provisioning", "write")
  has(out, "Writing to the floppy disk failed")
  ok(not w.server.env.fs.exists("/disk/nexus-provision.json"), "partial file removed")
end)

test("provisioning write: existing file needs confirmation", function()
  local w = newWorld()
  w.initServer(); w.floppy()
  w.nexus(w.server, {}, "provisioning", "write")
  local before = w.sim:readFile(w.server, "/disk/nexus-provision.json")
  local waiter = w.sim:spawn(w.server, function() w.server.env.sleep(2) end)
  w.sim:run(function() return waiter.done end, 10) -- created_at must differ on rewrite
  has(w.nexus(w.server, { "n" }, "provisioning", "write"), "Cancelled")
  eq(w.sim:readFile(w.server, "/disk/nexus-provision.json"), before, "kept on 'n'")
  has(w.nexus(w.server, { "y" }, "provisioning", "write"), "Wrote")
  ok(w.sim:readFile(w.server, "/disk/nexus-provision.json") ~= before, "rewritten on 'y'")
  has(w.nexus(w.server, {}, "provisioning", "write", "--force"), "Wrote")
end)

test("join registers a device end to end", function()
  local w = provisionedWorld()
  local out = w.nexus(w.client, {}, "join", "--name", "farm-01", "--profile", "reactor")
  has(out, "Joined network")
  local key = w.key(w.client)
  eq(key, w.key(w.server), "same network key")
  lacks(out, key, "console output")
  local device = w.json(w.client, "/nexus/system/device.json")
  ok(device.device_id:match("^dev%-%x+$"), "generated device id")
  eq(device.name, "farm-01", "name"); eq(device.profile, "reactor", "profile")
  local net = w.json(w.client, "/nexus/system/network.json")
  eq(net.role, "device", "role")
  eq(net.device_id, device.device_id, "device id in network.json")
  eq(net.network_id, w.json(w.server, "/nexus/system/network.json").network_id, "network id")
  ok(not w.client.env.fs.exists("/nexus/system/network.key.pending"), "pending key removed")
  local registry = w.json(w.server, "/nexus/system/devices.json")
  local record = registry.devices[device.device_id]
  ok(record, "registered on server")
  eq(record.computer_id, 2, "computer id comes from the transport"); eq(record.status, "active", "status")
  eq(record.name, "farm-01", "server name")
  has(w.sim:text(w.server), "device registered: " .. device.device_id)
  lacks(w.sim:text(w.server), key, "server log")
end)

test("joined device can use the shared network protocol afterwards", function()
  local w = provisionedWorld()
  w.nexus(w.client, {}, "join")
  local device = w.json(w.client, "/nexus/system/device.json")
  local serverId = w.json(w.server, "/nexus/system/network.json").server_device_id
  local r = w.rawRequest(w.client, device, serverId, "provisioning.status", {})
  eq(r.err, nil, "status error"); eq(r.data.status, "active", "status")
  r = w.rawRequest(w.client, device, serverId, "some.other.action", {})
  eq(r.err, "unauthorized", "unknown actions stay denied")
end)

test("join default name uses the computer label, falls back to cc-<id>", function()
  local w = provisionedWorld()
  w.nexus(w.client, {}, "join")
  eq(w.json(w.client, "/nexus/system/device.json").name, "farm", "label")
  local w2 = provisionedWorld()
  w2.client.label = "Bad/Label!"
  w2.nexus(w2.client, {}, "join")
  eq(w2.json(w2.client, "/nexus/system/device.json").name, "cc-2", "fallback")
end)

test("join validates --name and --timeout", function()
  local w = provisionedWorld()
  has(w.nexus(w.client, {}, "join", "--name", "bad/name"), "Device name")
  has(w.nexus(w.client, {}, "join", "--timeout", "0"), "--timeout")
  has(w.nexus(w.client, {}, "join", "--bogus"), "Unknown option")
  ok(not w.client.env.fs.exists("/nexus/system/network.key"), "nothing written")
end)

test("join without disk / drive / file", function()
  local w = provisionedWorld()
  w.sim:ejectDisk(w.client, "drive_0")
  has(w.nexus(w.client, {}, "join"), "no disk inserted")
  w.client.peripherals["drive_0"] = nil
  has(w.nexus(w.client, {}, "join"), "No disk drive found")
  w.sim:addDrive(w.client, "drive_0")
  w.sim:insertDisk(w.client, "drive_0", Sim.newDisk({}))
  has(w.nexus(w.client, {}, "join"), "has no nexus-provision.json")
end)

test("join rejects corrupted, tampered and unsupported provisioning files", function()
  local w = provisionedWorld()
  local path = "/disk/nexus-provision.json"
  local original = w.sim:readFile(w.client, path)
  local function mutate(fn)
    local data = w.client.env.textutils.unserializeJSON(original)
    fn(data)
    w.sim:writeFile(w.client, path, w.client.env.textutils.serializeJSON(data))
  end
  w.sim:writeFile(w.client, path, "{not json")
  has(w.nexus(w.client, {}, "join"), "not valid JSON")
  mutate(function(d) d.network_key = d.network_key:sub(1, 10) end)
  has(w.nexus(w.client, {}, "join"), "malformed")
  mutate(function(d) d.network_key = ("0"):rep(64) end)
  has(w.nexus(w.client, {}, "join"), "integrity check")
  mutate(function(d) d.config_format = 2 end)
  has(w.nexus(w.client, {}, "join"), "unsupported config_format 2")
  mutate(function(d) d.main_server_id = nil end)
  has(w.nexus(w.client, {}, "join"), "main_server_id")
  w.sim:writeFile(w.client, path, ("x"):rep(5000))
  has(w.nexus(w.client, {}, "join"), "unexpectedly large")
  for _, line in ipairs({ w.sim:text(w.client) }) do lacks(line, w.key(w.server), "error output") end
  ok(not w.client.env.fs.exists("/nexus/system/network.key"), "nothing written on any failure")
  ok(not w.client.env.fs.exists("/nexus/system/network.json"), "no network.json")
end)

test("join with the Main Server offline fails cleanly", function()
  local w = provisionedWorld()
  w.stopServer()
  local before = w.sim:readFile(w.client, "/nexus/system/device.json")
  local out = w.nexus(w.client, {}, "join", "--timeout", "3")
  has(out, "did not answer")
  eq(w.sim:readFile(w.client, "/nexus/system/device.json"), before, "device.json untouched")
  ok(not w.client.env.fs.exists("/nexus/system/network.key"), "no key kept")
  ok(not w.client.env.fs.exists("/nexus/system/network.key.pending"), "pending key removed")
end)

test("join without a modem fails cleanly", function()
  local w = provisionedWorld()
  w.client.peripherals["top"] = nil
  has(w.nexus(w.client, {}, "join"), "No usable modem")
  ok(not w.client.env.fs.exists("/nexus/system/network.key.pending"), "pending key removed")
end)

test("join out of radio range", function()
  local w = provisionedWorld()
  w.sim:blockLink(1, 2, true)
  has(w.nexus(w.client, {}, "join", "--timeout", "3"), "did not answer")
end)

test("join with a stale floppy (old network key) times out without leaking", function()
  local w = provisionedWorld()
  w.stopServer()
  local netId = w.json(w.server, "/nexus/system/network.json").network_id
  w.nexus(w.server, { "RESET " .. netId }, "network", "init", "--force")
  w.startServer()
  local out = w.nexus(w.client, {}, "join", "--timeout", "3")
  has(out, "did not answer")
  ok(not w.client.env.fs.exists("/nexus/system/network.key"), "stale key not installed")
end)

test("join with a floppy for another network id is refused by the server", function()
  local w = provisionedWorld()
  local path = "/disk/nexus-provision.json"
  local data = w.client.env.textutils.unserializeJSON(w.sim:readFile(w.client, path))
  data.network_id = "net-ffffffffffffffff"
  w.sim:writeFile(w.client, path, w.client.env.textutils.serializeJSON(data))
  has(w.nexus(w.client, {}, "join"), "different network")
  ok(not w.client.env.fs.exists("/nexus/system/network.json"), "nothing persisted")
  local reg = w.json(w.server, "/nexus/system/devices.json")
  ok(next(reg.devices) == nil, "no device registered")
end)

test("join refuses to overwrite an existing identity without --force", function()
  local w = provisionedWorld()
  w.nexus(w.client, {}, "join")
  local first = w.sim:readFile(w.client, "/nexus/system/device.json")
  local key = w.key(w.client)
  has(w.nexus(w.client, {}, "join"), "--force")
  eq(w.sim:readFile(w.client, "/nexus/system/device.json"), first, "identity kept")
  has(w.nexus(w.client, { "nope" }, "join", "--force"), "Cancelled")
  eq(w.sim:readFile(w.client, "/nexus/system/device.json"), first, "identity kept after wrong phrase")
  local out = w.nexus(w.client, { "REJOIN" }, "join", "--force")
  has(out, "Joined network")
  has(out, "is still registered")
  ok(w.sim:readFile(w.client, "/nexus/system/device.json") ~= first, "new identity")
  eq(w.key(w.client), key, "same network key")
  local count = 0
  for _ in pairs(w.json(w.server, "/nexus/system/devices.json").devices) do count = count + 1 end
  eq(count, 2, "old and new devices registered")
end)

test("join protects a manually configured device and the Main Server", function()
  local w = provisionedWorld()
  w.sim:writeFile(w.client, "/nexus/system/device.json", '{"device_id":"dev-manual","name":"hand","profile":"generic"}')
  w.sim:writeFile(w.client, "/nexus/system/network.key", ("cd"):rep(32))
  has(w.nexus(w.client, {}, "join"), "already has a Nexus identity")
  eq(w.key(w.client), ("cd"):rep(32), "manual key untouched")
  w.moveFloppy(w.client, w.server)
  has(w.nexus(w.server, {}, "join"), "is the Main Server")
end)

test("join rolls back local state if saving fails after registration", function()
  local w = provisionedWorld()
  local store = w.client.root
  local used = store:used()
  store.capacity = used + 330
  local out = w.nexus(w.client, {}, "join")
  has(out, "Registered on the Main Server but saving locally failed")
  has(out, "nexus device revoke dev-")
  ok(not w.client.env.fs.exists("/nexus/system/network.key"), "key rolled back")
  ok(not w.client.env.fs.exists("/nexus/system/network.json"), "network.json rolled back")
  eq(w.json(w.client, "/nexus/system/device.json").device_id, "CHANGE-ME-UNIQUE-ID", "device.json restored")
end)

test("duplicate registration: same computer is idempotent, other computer refused", function()
  local w = provisionedWorld()
  w.nexus(w.client, {}, "join")
  local device = w.json(w.client, "/nexus/system/device.json")
  local net = w.json(w.client, "/nexus/system/network.json")
  local payload = { config_format = 1, network_id = net.network_id, device_id = device.device_id,
    name = device.name, profile = device.profile }
  local r = w.rawRequest(w.client, device, net.main_server_id, "provisioning.register", payload)
  eq(r.err, nil, "repeat from same computer"); eq(r.data.already_registered, true, "flagged as existing")
  w.sim:writeFile(w.client2, "/nexus/system/network.key", w.key(w.client))
  r = w.rawRequest(w.client2, device, net.main_server_id, "provisioning.register", payload)
  eq(r.err, "device_exists", "other computer refused")
end)

test("server rejects malformed registrations", function()
  local w = provisionedWorld()
  w.nexus(w.client, {}, "join")
  local net = w.json(w.client, "/nexus/system/network.json")
  local me = { device_id = "dev-probe0000001", name = "p", profile = "generic" }
  w.sim:writeFile(w.client2, "/nexus/system/network.key", w.key(w.client))
  local function try(payload)
    return w.rawRequest(w.client2, me, net.main_server_id, "provisioning.register", payload).err
  end
  eq(try({ config_format = 1, network_id = net.network_id, device_id = "dev-someone-else", name = "x", profile = "g" }),
    "invalid_request", "payload id must equal envelope sender")
  eq(try({ config_format = 1, network_id = net.network_id, device_id = me.device_id, name = "bad/name", profile = "g" }),
    "invalid_request", "bad name")
  eq(try({ config_format = 9, network_id = net.network_id, device_id = me.device_id, name = "x", profile = "g" }),
    "unsupported_format", "format")
  eq(try({ config_format = 1, network_id = "net-other", device_id = me.device_id, name = "x", profile = "g" }),
    "wrong_network", "network")
end)

test("device management: list, info, revoke", function()
  local w = provisionedWorld()
  w.nexus(w.client, {}, "join", "--name", "farm-01")
  local id = w.json(w.client, "/nexus/system/device.json").device_id
  local list = w.nexus(w.server, {}, "devices")
  has(list, id); has(list, "farm-01"); has(list, "active"); has(list, "#2")
  local info = w.nexus(w.server, {}, "device", "info", id)
  has(info, "Computer ID:   2"); has(info, "Status:        active"); has(info, "Registered:")
  has(w.nexus(w.server, {}, "device", "info", "dev-nope"), "Device not found")
  has(w.nexus(w.server, {}, "device", "info"), "Usage")
  has(w.nexus(w.server, { "n" }, "device", "revoke", id), "Cancelled")
  has(w.nexus(w.server, {}, "devices", "--active"), id)
  local out = w.nexus(w.server, { "y" }, "device", "revoke", id)
  has(out, "revoked"); has(out, "key rotation")
  has(w.nexus(w.server, {}, "device", "revoke", id), "already revoked")
  lacks(w.nexus(w.server, {}, "devices", "--active"), id)
  has(w.nexus(w.server, {}, "devices"), "revoked")
  has(w.nexus(w.server, {}, "device", "info", id), "Revoked:")
  has(w.nexus(w.server, {}, "device", "revoke", "dev-nope", "--yes"), "Device not found")
  has(w.nexus(w.server, {}, "network", "info"), "0 active, 1 revoked")
end)

test("revoked device is refused by the Main Server and cannot re-register", function()
  local w = provisionedWorld()
  w.nexus(w.client, {}, "join")
  local device = w.json(w.client, "/nexus/system/device.json")
  local net = w.json(w.client, "/nexus/system/network.json")
  w.nexus(w.server, {}, "device", "revoke", device.device_id, "--yes")
  local r = w.rawRequest(w.client, device, net.main_server_id, "provisioning.status", {})
  eq(r.err, "device_revoked", "status after revoke")
  r = w.rawRequest(w.client, device, net.main_server_id, "provisioning.register", {
    config_format = 1, network_id = net.network_id, device_id = device.device_id,
    name = device.name, profile = device.profile })
  eq(r.err, "device_revoked", "re-registration")
  local stranger = { device_id = "dev-never-seen-1", name = "s", profile = "generic" }
  w.sim:writeFile(w.client2, "/nexus/system/network.key", w.key(w.client))
  eq(w.rawRequest(w.client2, stranger, net.main_server_id, "provisioning.status", {}).err,
    "unknown_device", "unregistered device")
end)

test("device commands are refused on a non-server computer", function()
  local w = provisionedWorld()
  w.nexus(w.client, {}, "join")
  has(w.nexus(w.client, {}, "devices"), "not the Nexus Main Server")
  has(w.nexus(w.client, {}, "network", "init"), "already exists")
  w.sim:clearText(w.client)
  has(w.nexus(w.client2, {}, "devices"), "No Nexus network exists")
end)

test("CLI argument errors", function()
  local w = newWorld()
  has(w.nexus(w.server, {}, "frobnicate"), "Unknown command")
  has(w.nexus(w.server, {}, "network", "init", "extra"), "Too many arguments")
  has(w.nexus(w.server, {}, "provisioning", "write", "--drive"), "needs a value")
  has(w.nexus(w.server, {}, "help"), "nexus join")
  has(w.nexus(w.server, {}), "nexus device revoke")
end)

test("server refuses to start with a damaged configuration", function()
  local w = newWorld()
  w.initServer()
  w.sim:writeFile(w.server, "/nexus/system/network.key", ("ab"):rep(32))
  has(w.nexus(w.server, {}, "server", "run"), "does not match")
  w.sim:writeFile(w.server, "/nexus/system/network.json", "{broken")
  has(w.nexus(w.server, {}, "server", "run"), "unreadable")
end)

test("the network key never appears in any console output", function()
  local all = table.concat(TRANSCRIPT, "\n")
  local sample = 0
  -- Individual tests compare output with the real key; this also scans the whole
  -- shared transcript for any 64+ character hex run, which is what a key looks like.
  for run in all:gmatch("%x+") do
    if #run >= 64 then fail("a 64+ character hex string was printed: " .. run:sub(1, 8) .. "...") end
    sample = sample + 1
  end
  ok(sample > 0, "transcript not empty")
end)

print(string.format("\n%d passed, %d failed", passed, #failures))
if #failures > 0 then
  for _, f in ipairs(failures) do print("\nFAILED: " .. f) end
  error("offline tests failed", 0)
end
