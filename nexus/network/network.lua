-- Nexus Network Service (starter)
-- This module is the sole owner of rednet.receive(). Do not receive directly
-- from application/profile code while Network.run() is active.
local Network = {}
Network.PROTOCOL = "nexus.v1"
Network.PROTOCOL_VERSION = 1
Network.device = nil
Network.modemName = nil

local function makeId()
  return tostring(os.getComputerID()) .. "-" .. tostring(os.epoch("utc")) .. "-" .. tostring(math.random(1, 2147483646))
end

function Network.open()
  local names = peripheral.getNames()
  for _, name in ipairs(names) do
    if peripheral.getType(name) == "modem" then
      local ok, wireless = pcall(peripheral.call, name, "isWireless")
      -- Ender Modems may expose a modem-compatible peripheral. Prefer any
      -- modem that can be opened; wireless is not required for Ender transport.
      if ok then
        rednet.open(name)
        Network.modemName = name
        return true, name, wireless
      end
    end
  end
  return false, "No compatible modem peripheral found"
end

function Network.setDevice(device)
  assert(type(device) == "table" and type(device.device_id) == "string", "device_id required")
  Network.device = device
end

function Network.newMessage(target, kind, action, payload)
  assert(Network.device, "Call Network.setDevice() first")
  return {
    protocol = Network.PROTOCOL_VERSION,
    message_id = makeId(),
    correlation_id = nil,
    sender = Network.device.device_id,
    target = target,
    type = kind or "event",
    action = action,
    sequence = os.epoch("utc"),
    payload = payload or {}
  }
end

function Network.send(targetComputerId, targetDeviceId, action, payload)
  local message = Network.newMessage(targetDeviceId, "request", action, payload)
  return rednet.send(targetComputerId, message, Network.PROTOCOL)
end

function Network.broadcast(action, payload)
  local message = Network.newMessage("*", "event", action, payload)
  return rednet.broadcast(message, Network.PROTOCOL)
end

function Network.run(handler)
  assert(type(handler) == "function", "handler callback required")
  while true do
    local senderComputerId, message = rednet.receive(Network.PROTOCOL)
    if type(message) == "table"
      and message.protocol == Network.PROTOCOL_VERSION
      and type(message.sender) == "string"
      and type(message.action) == "string"
      and (message.target == "*" or (Network.device and message.target == Network.device.device_id)) then
      local ok, err = pcall(handler, senderComputerId, message)
      if not ok then
        print("[Nexus Network] handler error: " .. tostring(err))
      end
    end
  end
end

return Network
