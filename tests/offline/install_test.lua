-- Offline tests for bootstrap/install.lua (simulated CC:Tweaked, fake raw.githubusercontent.com).
--   python3 tests/offline/run_with_lupa.py install_test.lua
-- Regenerate manifests first: python3 tools/build_manifest.py
local ROOT = NEXUS_ROOT or ((arg and arg[0] or ""):match("^(.*)/tests/offline/[^/]*$")) or "."
package.path = ROOT .. "/tests/offline/?.lua;" .. package.path
local Sim = require("cc_sim")

local BASE = "https://raw.githubusercontent.com/artinuwq/nexus-mesh/main"

local function hostRead(rel)
  local f = io.open(ROOT .. "/" .. rel, "rb")
  if not f then return nil end
  local s = f:read("*a"); f:close()
  return s
end

local function fail(msg) error(msg, 3) end
local function ok(cond, msg) if not cond then fail("assertion failed: " .. msg) end end
local function eq(a, b, msg) if a ~= b then fail(("%s: expected %s, got %s"):format(msg, tostring(b), tostring(a))) end end
local function has(text, needle, msg) if not text:find(needle, 1, true) then fail((msg or "output") .. " should contain '" .. needle .. "' but was:\n" .. text) end end

-- Fresh simulated computer with a fake GitHub behind http.get.
local function newWorld(overrides, baseUrl)
  baseUrl = baseUrl or BASE
  local sim = Sim.new()
  local c = sim:newComputer(1)
  local requests = {}
  c.env.http = {
    get = function(url)
      requests[#requests + 1] = url
      if url:sub(1, #baseUrl + 1) ~= baseUrl .. "/" then return nil, "Domain not allowed" end
      local rel = url:sub(#baseUrl + 2)
      local body = overrides and overrides[rel]
      if body == nil then body = hostRead(rel) end
      if body == nil then return nil, "Not Found" end
      -- GitHub serves what is in the repository: LF (see .gitattributes), even if this working copy has CRLF.
      body = body:gsub("\r\n", "\n")
      return { readAll = function() return body end, close = function() end }
    end
  }
  sim:installHostFile(c, ROOT .. "/bootstrap/install.lua", "/install.lua")
  return sim, c, requests
end

local function runInstaller(sim, c, ...)
  sim:clearText(c)
  sim:runToEnd(c, "/install.lua", ...)
  return sim:text(c)
end

local function sha(sim, c)
  return c.env.dofile("/nexus/updater/sha256.lua")
end

local function exists(c, path) return c.env.fs.exists(path) end
local function deviceOf(sim, c) return Sim.decodeJson(sim:readFile(c, "/nexus/system/device.json")) end

local manifest = Sim.decodeJson(hostRead("manifests/install.json"))
ok(manifest and manifest.files, "manifests/install.json must exist (run tools/build_manifest.py)")

local passed = 0
local function test(name, fn)
  local okc, err = pcall(fn)
  if not okc then print("FAIL  " .. name .. "\n      " .. tostring(err)); os.exit = nil; error("test failed: " .. name, 0) end
  passed = passed + 1
  print("ok    " .. name)
end

test("fresh install puts every file in place with matching hashes", function()
  local sim, c = newWorld()
  c.inputs = { "generic", "y" }
  local out = runInstaller(sim, c)
  has(out, "Available profiles", "profile list")
  has(out, "Installed", "summary")
  local S = sha(sim, c)
  for path, hash in pairs(manifest.files) do
    local data = sim:readFile(c, "/" .. path)
    ok(data, path .. " missing")
    eq(S.digest(data), hash, "hash of " .. path)
  end
  for path, hash in pairs(manifest.profiles.generic.files) do
    eq(S.digest(sim:readFile(c, "/" .. path) or ""), hash, "profile file " .. path)
  end
  ok(not exists(c, "/profiles/reactor-control"), "other profiles are not installed")
  eq(deviceOf(sim, c).profile, "generic", "device.json profile")
  ok(exists(c, "/nexus/lib/common.lua"), "shared library installed")
  ok(sim:readFile(c, "/nexus/system/device.json"), "device.json created")
  eq(Sim.decodeJson(sim:readFile(c, "/nexus/system/update.json")).base_url, BASE, "updater base_url")
  ok(not c.env.fs.exists("/.nexus-install"), "staging cleaned up")
  ok(not c.env.fs.exists("/nexus/tests"), "tests not installed by default")
  ok(c.shellPath:find("/nexus/bin", 1, true), "shell path updated")
end)

test("--yes skips the prompt and --tests installs self-tests to /nexus/tests", function()
  local sim, c = newWorld()
  runInstaller(sim, c, "--yes", "--tests")
  for path in pairs(manifest.tests) do
    ok(sim:readFile(c, "/nexus/" .. path), "/nexus/" .. path .. " missing")
  end
end)

test("answering n changes nothing", function()
  local sim, c = newWorld()
  c.inputs = { "1", "n" }
  local out = runInstaller(sim, c)
  has(out, "Cancelled", "message")
  ok(not c.env.fs.exists("/nexus"), "nothing installed")
  ok(not c.env.fs.exists("/startup.lua"), "no startup.lua")
end)

test("reinstall keeps local identity/config and backs up a foreign startup.lua", function()
  local sim, c = newWorld()
  runInstaller(sim, c, "--yes")
  sim:writeFile(c, "/nexus/system/device.json", '{"device_id":"dev-mine","name":"mine","profile":"generic"}')
  sim:writeFile(c, "/nexus/system/network.key", "SECRET")
  sim:writeFile(c, "/nexus/core/main.lua", "-- locally edited")
  sim:writeFile(c, "/startup.lua", "print('my own startup')")
  local out = runInstaller(sim, c, "--yes")
  has(out, "keeping 2 local config", "summary")
  eq(Sim.decodeJson(sim:readFile(c, "/nexus/system/device.json")).device_id, "dev-mine", "device.json kept")
  eq(sim:readFile(c, "/nexus/system/network.key"), "SECRET", "key kept")
  eq(sim:readFile(c, "/startup.lua.bak"), "print('my own startup')", "old startup backed up")
  eq(sha(sim, c).digest(sim:readFile(c, "/nexus/core/main.lua")), manifest.files["nexus/core/main.lua"], "main.lua restored")
end)

test("a tampered download aborts before touching the computer", function()
  local sim, c = newWorld({ ["nexus/core/main.lua"] = "print('evil')" })
  local out = runInstaller(sim, c, "--yes")
  has(out, "Hash mismatch", "error")
  has(out, "did not complete", "error")
  ok(not c.env.fs.exists("/nexus"), "nothing installed")
  ok(not c.env.fs.exists("/startup.lua"), "no startup.lua")
  ok(not c.env.fs.exists("/.nexus-install"), "staging cleaned up")
end)

test("a tampered sha256.lua is detected", function()
  local sim, c = newWorld({ ["nexus/updater/sha256.lua"] = "return { digest = function() return 'x' end }" })
  local out = runInstaller(sim, c, "--yes")
  has(out, "does not match the manifest", "error")
  ok(not c.env.fs.exists("/nexus"), "nothing installed")
end)

test("missing file on the server aborts cleanly", function()
  local sim, c = newWorld({})
  local real = c.env.http.get
  c.env.http.get = function(url) if url:find("network.lua", 1, true) then return nil, "Not Found" end return real(url) end
  local out = runInstaller(sim, c, "--yes")
  has(out, "Download failed for nexus/network/network.lua", "error")
  ok(not c.env.fs.exists("/nexus"), "nothing installed")
end)

test("manifest paths cannot escape or touch protected locations", function()
  for _, bad in ipairs({ "../evil.lua", "/rom/startup.lua", "nexus/system/network.key", "nexus/../../x", "rom/x.lua" }) do
    local m = Sim.decodeJson(hostRead("manifests/install.json"))
    m.files[bad] = string.rep("a", 64)
    local sim, c = newWorld({ ["manifests/install.json"] = Sim.encodeJson(m) })
    local out = runInstaller(sim, c, "--yes")
    has(out, "forbidden path", "error for " .. bad)
    ok(not c.env.fs.exists("/nexus"), "nothing installed for " .. bad)
  end
end)

test("--branch and --base change the download source", function()
  local sim, c, requests = newWorld(nil, "https://raw.githubusercontent.com/artinuwq/nexus-mesh/dev")
  runInstaller(sim, c, "--yes", "--branch=dev")
  ok(requests[1]:find("/nexus%-mesh/dev/manifests/install.json"), "branch used: " .. tostring(requests[1]))
  eq(Sim.decodeJson(sim:readFile(c, "/nexus/system/update.json")).base_url,
     "https://raw.githubusercontent.com/artinuwq/nexus-mesh/dev", "updater follows branch")
  local sim2, c2, req2 = newWorld(nil, "https://example.org/raw/x")
  runInstaller(sim2, c2, "--yes", "--base=https://example.org/raw/x/")
  ok(req2[1]:find("^https://example.org/raw/x/manifests/install.json"), "base used")
  local sim3, c3 = newWorld()
  local out = runInstaller(sim3, c3, "--base=http://insecure.example")
  has(out, "https://", "https required")
end)

test("the freshly installed updater accepts the installed state", function()
  local sim, c = newWorld()
  runInstaller(sim, c, "--yes")
  -- every file the stable manifest lists must already match what is installed
  local stable = Sim.decodeJson(hostRead("manifests/stable.json"))
  local S = sha(sim, c)
  for path, hash in pairs(stable.files) do
    local other = path:match("^profiles/([^/]+)/")
    if not other or other == "generic" then
      eq(S.digest(sim:readFile(c, "/" .. path) or ""), hash, "stable hash of " .. path)
    end
  end
end)

test("--profile installs only that profile and stores it in device.json", function()
  local sim, c = newWorld()
  local out = runInstaller(sim, c, "--yes", "--profile=reactor-control")
  has(out, "Profile: reactor-control", "summary")
  for path, hash in pairs(manifest.profiles["reactor-control"].files) do
    eq(sha(sim, c).digest(sim:readFile(c, "/" .. path) or ""), hash, path)
  end
  ok(not exists(c, "/profiles/generic"), "generic not installed")
  eq(deviceOf(sim, c).profile, "reactor-control", "device.json profile")
end)

test("interactive choice by number", function()
  local sim, c = newWorld()
  c.inputs = { "2", "y" }
  runInstaller(sim, c)
  eq(deviceOf(sim, c).profile, "reactor-control", "second profile in the sorted list")
end)

test("unknown profile is refused and lists the available ones", function()
  local sim, c = newWorld()
  local out = runInstaller(sim, c, "--yes", "--profile=nope")
  has(out, "Unknown profile 'nope'", "error")
  has(out, "generic, reactor-control", "available list")
  ok(not exists(c, "/nexus"), "nothing installed")
end)

test("reinstall keeps the current profile; --profile switches it and keeps identity", function()
  local sim, c = newWorld()
  runInstaller(sim, c, "--yes", "--profile=reactor-control")
  sim:writeFile(c, "/nexus/system/device.json", '{"device_id":"dev-mine","name":"mine","profile":"reactor-control"}')
  runInstaller(sim, c, "--yes")
  eq(deviceOf(sim, c).profile, "reactor-control", "profile kept without --profile")
  ok(not exists(c, "/profiles/generic"), "no switch to generic")
  runInstaller(sim, c, "--yes", "--profile=generic")
  local d = deviceOf(sim, c)
  eq(d.profile, "generic", "switched")
  eq(d.device_id, "dev-mine", "device id kept")
  ok(exists(c, "/profiles/generic/main.lua"), "new profile code installed")
end)

test("profile files must stay inside their own profile folder", function()
  local m = Sim.decodeJson(hostRead("manifests/install.json"))
  m.profiles.generic.files["profiles/reactor-control/evil.lua"] = string.rep("b", 64)
  local sim, c = newWorld({ ["manifests/install.json"] = Sim.encodeJson(m) })
  local out = runInstaller(sim, c, "--yes", "--profile=generic")
  has(out, "forbidden path", "error")
  ok(not exists(c, "/nexus"), "nothing installed")
end)

test("Nexus Core runs the code of the profile in device.json", function()
  local sim, c = newWorld()
  runInstaller(sim, c, "--yes", "--profile=reactor-control")
  sim:clearText(c)
  sim:runToEnd(c, "/nexus/core/main.lua")
  local last = c.shellRuns[#c.shellRuns]
  eq(last and last[1], "/profiles/reactor-control/main.lua", "profile entry point")
  has(sim:text(c), "profile: reactor-control", "banner")
  -- missing profile code gives a helpful message instead of a crash
  c.env.fs.delete("/profiles/reactor-control")
  sim:clearText(c)
  sim:runToEnd(c, "/nexus/core/main.lua")
  has(sim:text(c), "Run the installer again with --profile=reactor-control", "hint")
end)

test("the updater updates only this computer's profile", function()
  local overrides = {}
  local sim, c = newWorld(overrides)
  runInstaller(sim, c, "--yes", "--profile=generic")
  local newCode = "print('updated generic')\n"
  local stable = Sim.decodeJson(hostRead("manifests/stable.json"))
  stable.files["profiles/generic/main.lua"] = sha(sim, c).digest(newCode)
  stable.files["profiles/reactor-control/main.lua"] = string.rep("c", 64) -- would fail if it were fetched
  overrides["manifests/stable.json"] = Sim.encodeJson(stable)
  overrides["profiles/generic/main.lua"] = newCode
  sim:clearText(c)
  sim:runToEnd(c, "/nexus/updater/update.lua")
  has(sim:text(c), "Update complete", "updater output")
  eq(sim:readFile(c, "/profiles/generic/main.lua"), newCode, "own profile updated")
  ok(not exists(c, "/profiles/reactor-control"), "other profile not downloaded")
  sim:clearText(c)
  sim:runToEnd(c, "/nexus/updater/update.lua")
  has(sim:text(c), "Already up to date", "second run")
end)

test("nexus update runs the updater, reports the result and can reboot", function()
  local overrides = {}
  local sim, c = newWorld(overrides)
  runInstaller(sim, c, "--yes", "--profile=generic")
  local rebooted = 0
  c.env.os.reboot = function() rebooted = rebooted + 1 end
  -- 1) nothing to update
  sim:clearText(c)
  sim:runToEnd(c, "/nexus/bin/nexus.lua", "update")
  has(sim:text(c), "Already up to date", "current")
  eq(rebooted, 0, "no reboot when current")
  -- 2) publish a change
  local newCode = "print('v2')\n"
  local stable = Sim.decodeJson(hostRead("manifests/stable.json"))
  stable.files["profiles/generic/main.lua"] = sha(sim, c).digest(newCode)
  overrides["manifests/stable.json"] = Sim.encodeJson(stable)
  overrides["profiles/generic/main.lua"] = newCode
  sim:clearText(c)
  sim:runToEnd(c, "/nexus/bin/nexus.lua", "update")
  has(sim:text(c), "Update complete", "updated")
  has(sim:text(c), "Run `reboot`", "hint")
  eq(rebooted, 0, "no reboot without --reboot")
  eq(sim:readFile(c, "/profiles/generic/main.lua"), newCode, "file updated")
  -- 3) --reboot reboots only after a real update
  local v3 = "print('v3')\n"
  stable.files["profiles/generic/main.lua"] = sha(sim, c).digest(v3)
  overrides["manifests/stable.json"] = Sim.encodeJson(stable)
  overrides["profiles/generic/main.lua"] = v3
  sim:runToEnd(c, "/nexus/bin/nexus.lua", "update", "--reboot")
  eq(rebooted, 1, "rebooted once")
  sim:runToEnd(c, "/nexus/bin/nexus.lua", "update", "--reboot")
  eq(rebooted, 1, "no reboot when nothing changed")
end)

test("nexus update reports a failed update without rebooting", function()
  local overrides = {}
  local sim, c = newWorld(overrides)
  runInstaller(sim, c, "--yes", "--profile=generic")
  local rebooted = 0
  c.env.os.reboot = function() rebooted = rebooted + 1 end
  local stable = Sim.decodeJson(hostRead("manifests/stable.json"))
  stable.files["profiles/generic/main.lua"] = string.rep("d", 64)   -- hash that cannot match
  overrides["manifests/stable.json"] = Sim.encodeJson(stable)
  sim:clearText(c)
  sim:runToEnd(c, "/nexus/bin/nexus.lua", "update", "--reboot")
  has(sim:text(c), "Hash mismatch", "reason shown")
  eq(rebooted, 0, "no reboot after failure")
end)

print(("%d install tests passed"):format(passed))
