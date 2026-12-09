-- Nexus Network Service
-- One owner for rednet.receive(), authenticated envelopes, discovery,
-- logical Device ID addressing, async requests and replay protection.
local Network = {}

Network.PROTOCOL = "nexus.v1"
Network.PROTOCOL_VERSION = 1

local DEFAULTS = {
  key_path = "/nexus/system/network.key",
  peer_ttl = 30,
  replay_limit = 512,
  max_clock_skew_ms = 300000,
  poll_interval = 0.25,
  max_message_bytes = 32768
}

local device
local secret
local modemNames = {}
local peers = {}
local handlers = {}
local authorizer = nil
local pending = {}
local seen = {}
local seenOrder = {}
local sequence = 0
local running = false
local options = {}

local HMAC = dofile("/nexus/security/hmac.lua")

local function nowMs()
  return os.epoch("utc")
end

local function readSecret(path)
  if not fs.exists(path) then
    return nil, "Missing shared key: " .. path
  end
  local handle, err = fs.open(path, "r")
  if not handle then return nil, "Cannot open shared key: " .. tostring(err) end
  local value = handle.readAll()
  handle.close()
  value = value:gsub("%s+$", "")
  if #value < 32 then
    return nil, "Shared key must contain at least 32 bytes"
  end
  return value
end

local function isArray(value)
  local count, max = 0, 0
  for key in pairs(value) do
    if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then
      return false
    end
    count = count + 1
    if key > max then max = key end
  end
  return count > 0 and count == max
end

-- Stable JSON representation for HMAC. Only JSON-compatible values are allowed.
local function canonical(value, depth, visited)
  depth = depth or 0
  visited = visited or {}
  if depth > 20 then error("message nesting limit exceeded") end

  local kind = type(value)
  if kind == "nil" then return "null" end
  if kind == "boolean" then return value and "true" or "false" end
  if kind == "number" then
    if value ~= value or value == math.huge or value == -math.huge then
      error("non-finite number in message")
    end
    return string.format("%.17g", value)
  end
  if kind == "string" then return textutils.serializeJSON(value) end
  if kind ~= "table" then error("unsupported message value: " .. kind) end
  if getmetatable(value) ~= nil then error("metatables are not allowed in messages") end
  if visited[value] then error("cyclic message table") end
  visited[value] = true

  local result = {}
  if isArray(value) then
    for i = 1, #value do
      result[#result + 1] = canonical(value[i], depth + 1, visited)
    end
    visited[value] = nil
    return "[" .. table.concat(result, ",") .. "]"
  end

  local keys = {}
  for key in pairs(value) do
    if type(key) ~= "string" then error("JSON object keys must be strings") end
    keys[#keys + 1] = key
  end
  table.sort(keys)
  for _, key in ipairs(keys) do
    result[#result + 1] = textutils.serializeJSON(key) .. ":" ..
      canonical(value[key], depth + 1, visited)
  end
  visited[value] = nil
  return "{" .. table.concat(result, ",") .. "}"
end

local function unsignedMessage(message)
  local copy = {}
  for key, value in pairs(message) do
    if key ~= "auth" then copy[key] = value end
  end
  return canonical(copy)
end

local function signMessage(message)
  local encoded = unsignedMessage(message)
  if #encoded > options.max_message_bytes then
    error("message exceeds configured size limit")
  end
  message.auth = HMAC.sign(secret, encoded)
  return message
end

local function verifyMessage(message)
  if type(message) ~= "table" or type(message.auth) ~= "string" then
    return false, "missing authentication"
  end
  local ok, encoded = pcall(unsignedMessage, message)
  if not ok then return false, "invalid message encoding" end
  if #encoded > options.max_message_bytes then return false, "message too large" end
  local verified = HMAC.verify(secret, encoded, message.auth)
  if not verified then return false, "authentication failed" end
  return true
end

local function makeMessage(target, kind, action, payload, correlationId)
  sequence = sequence + 1
  local message = {
    protocol = Network.PROTOCOL_VERSION,
    message_id = device.device_id .. ":" .. tostring(nowMs()) .. ":" .. tostring(sequence),
    correlation_id = correlationId,
    sender = device.device_id,
    target = target,
    type = kind,
    action = action,
    timestamp = nowMs(),
    sequence = sequence,
    payload = payload or {}
  }
  return signMessage(message)
end

local function rememberMessage(sender, messageId)
  local key = sender .. "\0" .. messageId
  if seen[key] then return false end
  seen[key] = true
  seenOrder[#seenOrder + 1] = key
  while #seenOrder > options.replay_limit do
    local old = table.remove(seenOrder, 1)
    seen[old] = nil
  end
  return true
end

local function rememberPeer(senderComputerId, message)
  if message.sender == device.device_id then return end
  local peer = peers[message.sender] or { device_id = message.sender }
  peer.computer_id = senderComputerId
  peer.last_seen = os.clock()
  if message.action == "network.hello" or message.action == "network.hello_ack" then
    peer.name = message.payload.name
    peer.profile = message.payload.profile
  end
  peers[message.sender] = peer
end

local function transmit(computerId, targetDeviceId, kind, action, payload, correlationId)
  if not secret then return false, "Network is not initialized" end
  local message = makeMessage(targetDeviceId, kind, action, payload, correlationId)
  local ok, sent, err = pcall(rednet.send, computerId, message, Network.PROTOCOL)
  if not ok then return false, tostring(sent) end
  if sent == false then return false, tostring(err or "rednet.send failed") end
  return true, message.message_id
end

local function resolvePeer(deviceId)
  local peer = peers[deviceId]
  if not peer then return nil, "Unknown device: " .. tostring(deviceId) end
  if os.clock() - peer.last_seen > options.peer_ttl then
    peers[deviceId] = nil
    return nil, "Device is offline or has not been discovered recently"
  end
  return peer
end

local function callHandler(action, senderComputerId, message)
  local callback = handlers[action]
  if not callback then
    if message.type == "request" then
      Network.respond(message, nil, "no_handler")
    end
    return
  end

  local ok, result, handlerError = pcall(callback, message.payload, message, senderComputerId)
  if not ok then
    print("[Nexus Network] handler error (" .. action .. "): " .. tostring(result))
    if message.type == "request" then Network.respond(message, nil, "handler_error") end
    return
  end

  -- Returning a value from a request handler automatically sends a response.
  -- Return nil to handle the request asynchronously and call Network.respond later.
  if message.type == "request" and result ~= nil then
    Network.respond(message, result, handlerError)
  elseif message.type == "request" and handlerError ~= nil then
    Network.respond(message, nil, handlerError)
  end
end

local function processResponse(message)
  local requestId = message.correlation_id
  local request = requestId and pending[requestId]
  if not request or request.target ~= message.sender then return end
  pending[requestId] = nil
  local payload = type(message.payload) == "table" and message.payload or {}
  local ok, err = pcall(request.callback, payload.data, payload.error, message)
  if not ok then
    print("[Nexus Network] response callback error: " .. tostring(err))
  end
end

local function processMessage(senderComputerId, message)
  if type(message) ~= "table"
    or message.protocol ~= Network.PROTOCOL_VERSION
    or type(message.sender) ~= "string"
    or type(message.target) ~= "string"
    or type(message.message_id) ~= "string"
    or type(message.action) ~= "string"
    or type(message.type) ~= "string"
    or type(message.timestamp) ~= "number"
    or type(message.payload) ~= "table" then
    return
  end

  if message.target ~= "*" and message.target ~= device.device_id then return end

  local authenticated, authError = verifyMessage(message)
  if not authenticated then
    -- Avoid flooding the terminal with unauthenticated packets.
    return
  end

  local age = math.abs(nowMs() - message.timestamp)
  if age > options.max_clock_skew_ms then return end
  if not rememberMessage(message.sender, message.message_id) then return end

  rememberPeer(senderComputerId, message)

  if message.action == "network.hello" then
    transmit(senderComputerId, message.sender, "event", "network.hello_ack", {
      name = device.name,
      profile = device.profile
    })
    return
  elseif message.action == "network.hello_ack" then
    local peer = peers[message.sender]
    if peer then
      peer.name = message.payload.name
      peer.profile = message.payload.profile
    end
    return
  elseif message.type == "response" then
    processResponse(message)
    return
  elseif message.type ~= "event" and message.type ~= "request" then
    return
  end

  if not authorizer then
    if message.type == "request" then Network.respond(message, nil, "unauthorized") end
    return
  end

  local authOk, allowed, reason = pcall(
    authorizer, message.sender, message.action, message.payload, message
  )
  if not authOk or allowed ~= true then
    if message.type == "request" then
      Network.respond(message, nil, reason or "unauthorized")
    end
    return
  end

  callHandler(message.action, senderComputerId, message)
end

function Network.init(deviceConfig, customOptions)
  assert(type(deviceConfig) == "table" and type(deviceConfig.device_id) == "string",
    "device_id is required")
  assert(deviceConfig.device_id ~= "" and not deviceConfig.device_id:find("CHANGE%-ME"),
    "Set a unique device_id in /nexus/system/device.json")

  options = {}
  for key, value in pairs(DEFAULTS) do options[key] = value end
  for key, value in pairs(customOptions or {}) do options[key] = value end

  device = deviceConfig
  local key, err = readSecret(options.key_path)
  if not key then return false, err end
  secret = key
  peers, handlers, pending, seen, seenOrder = {}, {}, {}, {}, {}
  authorizer = nil
  sequence = 0
  return true
end

-- Setter alias retained for convenience; initialization still requires the shared key.
function Network.setDevice(deviceConfig)
  local ok, err = Network.init(deviceConfig)
  if not ok then error(err, 2) end
end

local function isModemPeripheral(name)
  if peripheral.hasType then
    return peripheral.hasType(name, "modem")
  end
  local types = { peripheral.getType(name) }
  for _, peripheralType in ipairs(types) do
    if peripheralType == "modem" then return true end
  end
  return false
end

function Network.open(preferredModem)
  local names = peripheral.getNames()
  local opened = {}
  for _, name in ipairs(names) do
    if (not preferredModem or name == preferredModem) and isModemPeripheral(name) then
      local ok = pcall(rednet.open, name)
      if ok then opened[#opened + 1] = name end
    end
  end
  modemNames = opened
  if #opened == 0 then return false, "No Rednet-compatible modem could be opened" end
  return true, opened
end

function Network.on(action, callback)
  assert(type(action) == "string" and type(callback) == "function", "action and callback required")
  handlers[action] = callback
end

function Network.off(action)
  handlers[action] = nil
end

-- Remote application actions are denied until an explicit policy is installed.
-- The callback must return true to allow an action.
function Network.setAuthorizer(callback)
  assert(callback == nil or type(callback) == "function", "authorizer must be a function")
  authorizer = callback
end

function Network.discover()
  assert(device and secret, "Call Network.init() first")
  return Network.broadcast("network.hello", {
    name = device.name,
    profile = device.profile
  })
end

function Network.getPeer(deviceId)
  local peer, err = resolvePeer(deviceId)
  if not peer then return nil, err end
  local copy = {}
  for key, value in pairs(peer) do copy[key] = value end
  return copy
end

function Network.getPeers()
  local result = {}
  for deviceId in pairs(peers) do
    local peer = resolvePeer(deviceId)
    if peer then
      local copy = {}
      for key, value in pairs(peer) do copy[key] = value end
      result[#result + 1] = copy
    end
  end
  table.sort(result, function(a, b) return a.device_id < b.device_id end)
  return result
end

function Network.send(targetDeviceId, action, payload)
  local peer, err = resolvePeer(targetDeviceId)
  if not peer then return false, err end
  return transmit(peer.computer_id, targetDeviceId, "event", action, payload)
end

function Network.broadcast(action, payload)
  assert(device and secret, "Call Network.init() first")
  local message = makeMessage("*", "event", action, payload)
  local ok, sent, err = pcall(rednet.broadcast, message, Network.PROTOCOL)
  if not ok then return false, tostring(sent) end
  if sent == false then return false, tostring(err or "rednet.broadcast failed") end
  return true, message.message_id
end

function Network.request(targetDeviceId, action, payload, callback, timeout)
  assert(type(callback) == "function", "request callback is required")
  timeout = timeout or 5
  assert(type(timeout) == "number" and timeout > 0, "timeout must be a positive number")
  local peer, err = resolvePeer(targetDeviceId)
  if not peer then return nil, err end

  local message = makeMessage(targetDeviceId, "request", action, payload)
  pending[message.message_id] = {
    callback = callback,
    expires = os.clock() + timeout,
    target = targetDeviceId
  }

  local ok, sent, sendError = pcall(rednet.send, peer.computer_id, message, Network.PROTOCOL)
  if not ok or sent == false then
    pending[message.message_id] = nil
    return nil, tostring(ok and (sendError or "rednet.send failed") or sent)
  end
  return message.message_id
end

function Network.respond(requestMessage, data, responseError)
  assert(type(requestMessage) == "table"
    and type(requestMessage.sender) == "string"
    and type(requestMessage.message_id) == "string", "invalid request message")
  local peer, err = resolvePeer(requestMessage.sender)
  if not peer then return false, err end
  return transmit(
    peer.computer_id,
    requestMessage.sender,
    "response",
    requestMessage.action .. ".response",
    { data = data, error = responseError },
    requestMessage.message_id
  )
end

function Network.run()
  assert(device and secret, "Call Network.init() first")
  assert(#modemNames > 0, "Call Network.open() before Network.run()")
  running = true

  while running do
    local senderComputerId, message = rednet.receive(Network.PROTOCOL, options.poll_interval)
    if senderComputerId then
      local ok, err = pcall(processMessage, senderComputerId, message)
      if not ok then
        print("[Nexus Network] packet processing error: " .. tostring(err))
      end
    end

    local current = os.clock()
    for requestId, request in pairs(pending) do
      if current >= request.expires then
        pending[requestId] = nil
        local ok, err = pcall(request.callback, nil, "timeout", {
          target = request.target,
          correlation_id = requestId
        })
        if not ok then
          print("[Nexus Network] timeout callback error: " .. tostring(err))
        end
      end
    end

    for deviceId, peer in pairs(peers) do
      if current - peer.last_seen > options.peer_ttl then peers[deviceId] = nil end
    end
  end
end

function Network.stop()
  running = false
end

function Network.isRunning()
  return running
end

return Network
