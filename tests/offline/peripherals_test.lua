-- Offline test for `nexus peripherals` (simulated CC:Tweaked with a fake peripheral set).
--   python3 tests/offline/run_with_lupa.py peripherals_test.lua
local ROOT = NEXUS_ROOT or ((arg and arg[0] or ""):match("^(.*)/tests/offline/[^/]*$")) or "."
package.path = ROOT .. "/tests/offline/?.lua;" .. package.path
local Sim = require("cc_sim")

local function has(text, needle, msg) if not text:find(needle, 1, true) then error((msg or "output") .. " should contain '" .. needle .. "' but was:\n" .. text, 2) end end
local function lacks(text, needle, msg) if text:find(needle, 1, true) then error((msg or "output") .. " must not contain '" .. needle .. "'", 2) end end

local function world(devices)
  local sim = Sim.new()
  local c = sim:newComputer(1)
  local calls = {}
  c.env.peripheral = {
    getNames = function() local n = {}; for name in pairs(devices) do n[#n + 1] = name end; table.sort(n); return n end,
    getType = function(name) return devices[name] and devices[name].type end,
    getMethods = function(name) return devices[name] and devices[name].methods end,
    call = function(name, method, ...)
      calls[#calls + 1] = { name = name, method = method, args = { ... } }
      return devices[name].results and devices[name].results[method]
    end
  }
  sim:installHostFile(c, ROOT .. "/nexus/bin/nexus.lua", "/nexus/bin/nexus.lua")
  sim:installHostFile(c, ROOT .. "/nexus/lib/peripherals.lua", "/nexus/lib/peripherals.lua")
  return sim, c, calls
end

local function run(sim, c, inputs, ...)
  c.inputs = inputs
  sim:clearText(c)
  sim:runToEnd(c, "/nexus/bin/nexus.lua", ...)
  return sim:text(c)
end

local DEVICES = {
  fission_0 = { type = "fissionReactorLogicAdapter", methods = { "scram", "getStatus", "setBurnRate" }, results = { getStatus = true } },
  monitor_0 = { type = "monitor", methods = { "write", "getSize" } },
  weird_0 = { type = "some_mod_thing", methods = {} }
}

local passed = 0
local function test(name, fn) fn(); passed = passed + 1; print("ok    " .. name) end

test("lists friendly names, 0 exits", function()
  local sim, c = world(DEVICES)
  local out = run(sim, c, { "0" }, "peripherals")
  has(out, "1) Mekanism fission reactor  [fission_0]", "reactor entry")
  has(out, "2) Monitor  [monitor_0]", "monitor entry")
  has(out, "3) some_mod_thing  [weird_0]", "unknown type shown raw")
  has(out, "0) exit", "exit entry")
end)

test("choosing a device lists its actions, 0 goes back then exits", function()
  local sim, c, calls = world(DEVICES)
  local out = run(sim, c, { "1", "0", "0" }, "peripherals")
  has(out, "actions:", "action list")
  has(out, "1) getStatus", "sorted, read-only first alphabetically")
  has(out, "2) scram  (changes state)", "state-changing flag")
  has(out, "0) back", "back entry")
  assert(#calls == 0, "nothing was called")
end)

test("read-only method runs without confirmation and prints its result", function()
  local sim, c, calls = world(DEVICES)
  local out = run(sim, c, { "1", "1", "", "0", "0" }, "peripheral")   -- alias
  assert(#calls == 1 and calls[1].method == "getStatus" and calls[1].name == "fission_0", "getStatus called")
  has(out, "true", "result printed")
end)

test("state-changing method asks first; arguments are parsed", function()
  local sim, c, calls = world(DEVICES)
  -- sorted: getStatus, scram, setBurnRate. Pick setBurnRate (3): decline, then accept with an argument.
  run(sim, c, { "1", "3", "n", "3", "y", "1.5 true abc", "0", "0" }, "peripherals")
  assert(#calls == 1, "called exactly once, got " .. #calls)
  assert(calls[1].method == "setBurnRate", "method")
  assert(calls[1].args[1] == 1.5 and calls[1].args[2] == true and calls[1].args[3] == "abc", "args parsed")
end)

test("invalid choices do not crash; empty system is reported", function()
  local sim, c = world(DEVICES)
  local out = run(sim, c, { "9", "x", "0" }, "peripherals")
  has(out, "No such item.", "message")
  local sim2, c2 = world({})
  has(run(sim2, c2, {}, "peripherals"), "No peripherals attached.", "empty")
  has(run(sim, c, {}, "help"), "nexus peripherals", "help lists the command")
end)

print(("%d peripheral tests passed"):format(passed))
