-- Copy to /nexus/tests on two computers.
-- Run each computer with the OTHER computer's Nexus Device ID:
-- lua /nexus/tests/network_smoke.lua <peer-device-id>
local peerId = ...
assert(type(peerId) == "string" and peerId ~= "", "Usage: network_smoke.lua <peer-device-id>")

local function readJson(path)
  local handle, err = fs.open(path, "r")
  assert(handle, tostring(err))
  local value = textutils.unserializeJSON(handle.readAll())
  handle.close()
  assert(type(value) == "table", "Invalid JSON: " .. path)
  return value
end

local device = readJson("/nexus/system/device.json")
local Network = dofile("/nexus/network/network.lua")

local ok, err = Network.init(device)
assert(ok, tostring(err))
ok, err = Network.open()
assert(ok, tostring(err))

Network.setAuthorizer(function(senderDeviceId, action)
  return action == "test.echo"
end)

Network.on("test.echo", function(payload)
  return {
    echo = payload,
    responder = device.device_id
  }
end)

local completed = false
local function application()
  print("Local Device ID: " .. device.device_id)
  print("Discovering peer: " .. peerId)
  Network.discover()

  while not Network.getPeer(peerId) do
    os.sleep(1)
    Network.discover()
  end

  local requestId, requestError = Network.request(
    peerId,
    "test.echo",
    { sent_at = os.epoch("utc"), from = device.device_id },
    function(data, responseError)
      if responseError then
        print("Network test failed: " .. tostring(responseError))
      elseif type(data) == "table"
        and data.responder == peerId
        and type(data.echo) == "table"
        and data.echo.from == device.device_id then
        print("Network test: PASS")
      else
        print("Network test failed: unexpected response")
      end
      completed = true
    end,
    8
  )

  if not requestId then
    print("Could not send request: " .. tostring(requestError))
    return
  end

  while not completed do os.sleep(0.1) end
end

parallel.waitForAny(Network.run, application)
