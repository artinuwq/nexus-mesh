-- In-game self-test for the provisioning modules (no modem, drive or second
-- computer needed). Copy to /nexus/tests and run:
--   lua /nexus/tests/provisioning_selftest.lua
-- It works in a scratch directory and removes it afterwards; it never touches
-- /nexus/system.
local Common = dofile("/nexus/provisioning/common.lua")
local Registry = dofile("/nexus/provisioning/registry.lua")
local Server = dofile("/nexus/provisioning/server.lua")
local Random = dofile("/nexus/security/random.lua")

local SCRATCH = "/nexus/tests/tmp-provisioning"
local paths = Common.paths(SCRATCH .. "/system")
if fs.exists(SCRATCH) then fs.delete(SCRATCH) end

local checks = 0
local function check(condition, message)
  checks = checks + 1
  if not condition then error("FAIL: " .. message, 2) end
end

local ok, err = pcall(function()
  -- Random -------------------------------------------------------------
  local seen = {}
  for _ = 1, 20 do
    local value = Random.hex(32, { jitter = false })
    check(#value == 64 and value:match("^%x+$"), "random key shape")
    check(not seen[value], "random keys must not repeat")
    seen[value] = true
  end

  -- Identifiers and labels ---------------------------------------------
  check(Common.newDeviceId():match("^dev%-%x+$"), "device id format")
  check(Common.newNetworkId():match("^net%-%x+$"), "network id format")
  check(Common.isValidId("dev-0a1b2c") and not Common.isValidId("a b") and not Common.isValidId("../x"),
    "id validation")
  check(Common.isPlaceholderId("CHANGE-ME-UNIQUE-ID") and not Common.isPlaceholderId("dev-1234"),
    "placeholder detection")
  check(Common.cleanLabel("farm-01") == "farm-01", "label accepted")
  check(Common.cleanLabel("  spaced name ") == "spaced name", "label trimmed")
  check(Common.cleanLabel("") == nil and Common.cleanLabel(("x"):rep(33)) == nil
    and Common.cleanLabel("bad/name") == nil, "bad labels rejected")

  -- Provisioning file validation ---------------------------------------
  local key = Common.newKey()
  local function provision()
    return {
      config_format = 1, protocol = "nexus.v1", network_id = "net-abc123",
      main_server_id = "srv-1234", network_key = key, key_check = Common.keyCheck(key)
    }
  end
  check(Common.validateProvision(provision()), "valid provisioning accepted")
  local bad = provision(); bad.network_key = key:sub(1, 63) .. "g"
  check(not Common.validateProvision(bad), "malformed key rejected")
  bad = provision(); bad.network_key = key:sub(1, 63) .. (key:sub(64) == "0" and "1" or "0")
  check(not Common.validateProvision(bad), "key integrity check must fail")
  bad = provision(); bad.config_format = 2
  check(not Common.validateProvision(bad), "unknown config_format rejected")
  bad = provision(); bad.main_server_id = nil
  check(not Common.validateProvision(bad), "missing server id rejected")
  bad = provision(); bad.protocol = "other"
  check(not Common.validateProvision(bad), "wrong protocol rejected")
  local _, reason = Common.validateProvision(bad)
  check(not reason:find(key, 1, true), "validation errors must not echo the key")
  check(not Common.validateProvision("text") and not Common.validateProvision(nil), "non-table rejected")

  -- Atomic files ---------------------------------------------------------
  local file = SCRATCH .. "/atomic.json"
  check(Common.writeJson(file, { a = 1 }), "writeJson")
  check(Common.readJson(file).a == 1, "readJson")
  check(Common.writeJson(file, { a = 2 }) and Common.readJson(file).a == 2, "overwrite")
  fs.move(file, file .. ".old") -- simulate a crash between the two moves
  check(Common.readJson(file).a == 2, "interrupted write is recovered")

  -- Registry -------------------------------------------------------------
  local reg = SCRATCH .. "/registry-paths"
  local rp = Common.paths(reg)
  local entry = { device_id = "dev-aaa111", name = "a", profile = "generic", computer_id = 5 }
  local record, state = Registry.register(rp, "net-x", entry)
  check(record and state == "created" and record.status == "active", "register creates")
  record, state = Registry.register(rp, "net-x", entry)
  check(record and state == "existing", "same computer re-registers idempotently")
  entry.computer_id = 6
  local none, code = Registry.register(rp, "net-x", entry)
  check(none == nil and code == "device_exists", "other computer cannot take the ID")
  check(Registry.isActive(rp, "net-x", "dev-aaa111"), "active after register")
  local revoked, rstate = Registry.revoke(rp, "net-x", "dev-aaa111")
  check(revoked and rstate == "revoked" and revoked.revoked_at, "revoke")
  check(select(2, Registry.revoke(rp, "net-x", "dev-aaa111")) == "already_revoked", "revoke twice")
  check(not Registry.isActive(rp, "net-x", "dev-aaa111"), "inactive after revoke")
  entry.computer_id = 5
  none, code = Registry.register(rp, "net-x", entry)
  check(none == nil and code == "device_revoked", "revoked ID cannot re-register")
  check(select(2, Registry.revoke(rp, "net-x", "dev-missing")) == "not_found", "unknown revoke")
  check(select(2, Registry.list(rp, "net-other")) == "registry_mismatch", "network mismatch detected")
  check(#Registry.list(rp, "net-x") == 1, "list")
  local savedMax = Registry.MAX_DEVICES
  Registry.MAX_DEVICES = 1
  none, code = Registry.register(rp, "net-x", { device_id = "dev-bbb222", name = "b",
    profile = "generic", computer_id = 7 })
  Registry.MAX_DEVICES = savedMax
  check(none == nil and code == "registry_full", "registry capacity limit")

  -- Network initialization ----------------------------------------------
  local info, initCode = Server.initNetwork({ paths = paths })
  check(info and info.network_id and info.server_device_id, "init succeeds")
  check(info.network_key == nil and info.key == nil, "init result carries no key")
  local keyBefore = Common.readKey(paths.key)
  check(keyBefore and #keyBefore == 64, "key stored")
  local again, againCode = Server.initNetwork({ paths = paths })
  check(again == nil and againCode == "already_initialized", "re-init refused")
  check(Common.readKey(paths.key) == keyBefore, "refused re-init keeps the key")
  local cancelled, cancelCode = Server.initNetwork({ paths = paths, force = true,
    confirm = function() return false end })
  check(cancelled == nil and cancelCode == "cancelled", "force without confirmation cancelled")
  check(Common.readKey(paths.key) == keyBefore, "cancelled re-init keeps the key")
  local forced = Server.initNetwork({ paths = paths, force = true,
    confirm = function(phrase) return phrase:find("^RESET net%-") ~= nil end })
  check(forced and forced.network_id ~= info.network_id and forced.archived, "forced re-init archives")
  check(Common.readKey(paths.key) ~= keyBefore, "forced re-init rotates key")
  check(#fs.list(forced.archived) == 3, "old key, config and registry archived")
  local cfg, cfgKey = Server.loadConfig(paths)
  check(cfg and cfg.network_id == forced.network_id and cfgKey, "config loads")
end)

if fs.exists(SCRATCH) then fs.delete(SCRATCH) end
if not ok then error(err, 0) end
print("Nexus provisioning self-test: PASS (" .. checks .. " checks)")
