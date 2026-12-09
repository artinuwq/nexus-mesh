-- Run in CC:Tweaked after copying this file to /nexus/tests:
-- lua /nexus/tests/crypto_selftest.lua
local SHA256 = dofile("/nexus/updater/sha256.lua")
local HMAC = dofile("/nexus/security/hmac.lua")

assert(SHA256.digest("") ==
  "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "SHA-256 empty-string test failed")
assert(SHA256.digest("abc") ==
  "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  "SHA-256 abc test failed")

local key = string.rep(string.char(0x0b), 32)
local expected = "ff93ec2187b47cd68b0f940d239befe23ae3e37014fec990ae011364868bab46"
assert(HMAC.sign(key, "Nexus HMAC self-test") == expected, "HMAC-SHA256 test failed")
assert(HMAC.verify(key, "Nexus HMAC self-test", expected), "HMAC verify failed")
assert(not HMAC.verify(key, "tampered", expected), "HMAC accepted tampered content")

print("Nexus crypto self-test: PASS")
