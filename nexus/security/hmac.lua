-- HMAC-SHA256 for Nexus messages.
-- Uses the project's pure-Lua SHA-256 implementation.
local SHA256 = dofile("/nexus/updater/sha256.lua")

local function hexToBinary(hex)
  assert(type(hex) == "string" and #hex % 2 == 0, "invalid hex digest")
  return (hex:gsub("..", function(byte)
    return string.char(tonumber(byte, 16))
  end))
end

local function digestRaw(message)
  return hexToBinary(SHA256.digest(message))
end

local function xorByteString(value, byte)
  local out = {}
  for i = 1, #value do
    out[i] = string.char(bit32.bxor(value:byte(i), byte))
  end
  return table.concat(out)
end

local function hmac(key, message)
  assert(type(key) == "string" and #key >= 32, "HMAC key must contain at least 32 bytes")
  assert(type(message) == "string", "HMAC message must be a string")

  if #key > 64 then key = digestRaw(key) end
  key = key .. string.rep("\0", 64 - #key)

  local inner = xorByteString(key, 0x36)
  local outer = xorByteString(key, 0x5c)
  return SHA256.digest(outer .. digestRaw(inner .. message))
end

local function constantTimeEqual(a, b)
  if type(a) ~= "string" or type(b) ~= "string" or #a ~= #b then
    return false
  end
  local diff = 0
  for i = 1, #a do
    diff = bit32.bor(diff, bit32.bxor(a:byte(i), b:byte(i)))
  end
  return diff == 0
end

return {
  sign = hmac,
  verify = function(key, message, signature)
    if type(signature) ~= "string" or #signature ~= 64 then return false end
    return constantTimeEqual(hmac(key, message), signature)
  end
}
