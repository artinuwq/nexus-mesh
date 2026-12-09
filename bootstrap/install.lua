-- Nexus installer for CC:Tweaked.
--
--   wget run https://raw.githubusercontent.com/artinuwq/nexus-mesh/main/bootstrap/install.lua
--
-- Options (append after the URL):
--   --branch=NAME   install from another branch (default: main)
--   --base=URL      install from another raw-content base URL (forks, mirrors)
--   --tests         also install the self-tests into /nexus/tests
--   --yes           do not ask for confirmation
--   --help
--
-- It downloads manifests/install.json, downloads every listed file into a
-- staging folder, verifies each SHA-256, and only then copies the files into
-- place (with backup and rollback). Local identity/config in /nexus/system is
-- created only when missing and never overwritten. Nothing is deleted.
local DEFAULT_BASE = "https://raw.githubusercontent.com/artinuwq/nexus-mesh"
local DEFAULT_BRANCH = "main"
local MANIFEST = "manifests/install.json"
local WORK = "/.nexus-install"
local STAGE, BACKUP = WORK .. "/stage", WORK .. "/backup"
local SHA_PATH = "nexus/updater/sha256.lua"
local CONFIG_ALLOWED = { ["nexus/system/device.json"] = true, ["nexus/system/update.json"] = true }

local args = { ... }

local function parseArgs(argv)
  local o = { base = DEFAULT_BASE .. "/" .. DEFAULT_BRANCH }
  local i = 1
  while i <= #argv do
    local a = argv[i]
    local name, value = a:match("^%-%-([%w%-]+)=(.*)$")
    if not name then name = a:match("^%-%-([%w%-]+)$") end
    if not name then return nil, "Unknown argument: " .. a end
    if name == "branch" or name == "base" then
      if value == nil then i = i + 1; value = argv[i] end
      if not value or value == "" then return nil, "Option --" .. name .. " needs a value." end
      if name == "branch" then
        if not value:match("^[%w%._%-/]+$") then return nil, "Invalid branch name." end
        o.base = DEFAULT_BASE .. "/" .. value
      else
        o.base = value
      end
    elseif name == "tests" then o.tests = true
    elseif name == "yes" then o.yes = true
    elseif name == "help" then o.help = true
    else return nil, "Unknown option --" .. name end
    i = i + 1
  end
  o.base = o.base:gsub("/+$", "")
  if not o.base:match("^https://") then return nil, "Base URL must start with https://" end
  return o
end

local function readFile(path)
  if not fs.exists(path) or fs.isDir(path) then return nil end
  local h = fs.open(path, "rb") or fs.open(path, "r")
  if not h then return nil end
  local s = h.readAll(); h.close()
  return s
end

local function writeFile(path, data)
  local dir = fs.getDir(path)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  local h = fs.open(path, "wb") or fs.open(path, "w")
  if not h then error("Cannot write /" .. path:gsub("^/", "") .. " (disk full or read-only?)", 0) end
  h.write(data); h.close()
end

local function copyFile(from, to)
  local dir = fs.getDir(to)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  if fs.exists(to) then fs.delete(to) end
  fs.copy(from, to)
end

local function httpGet(url)
  local lastErr = "unknown error"
  for attempt = 1, 3 do
    local r, err = http.get(url, nil, true)
    if r then
      local body = r.readAll(); r.close()
      if body then return body end
      lastErr = "empty response"
    else
      lastErr = tostring(err)
    end
    if attempt < 3 then sleep(1) end
  end
  return nil, lastErr
end

local function validPath(path, group)
  if type(path) ~= "string" or path == "" or path:find("%z") or path:find("\\", 1, true) then return false end
  if path:sub(1, 1) == "/" then return false end
  for part in path:gmatch("[^/]+") do
    if part == ".." or part == "." then return false end
  end
  if group == "files" then
    if path == "startup.lua" then return true end
    if path:match("^nexus/system/") then return false end
    return path:match("^nexus/") ~= nil or path:match("^profiles/") ~= nil or path:match("^applications/") ~= nil
  elseif group == "config" then
    return CONFIG_ALLOWED[path] == true
  elseif group == "tests" then
    return path:match("^tests/[%w_%-%.]+%.lua$") ~= nil
  end
  return false
end

local function validHash(h)
  return type(h) == "string" and #h == 64 and h:match("^[0-9a-fA-F]+$") ~= nil
end

local function cleanup()
  if fs.exists(WORK) then fs.delete(WORK) end
end

local HELP = {
  "Nexus installer",
  "  wget run <url>/bootstrap/install.lua [--branch=NAME] [--base=URL] [--tests] [--yes]",
}

local function run(opts)
  if not http or not http.get then
    error("The HTTP API is disabled. Enable it in the CC:Tweaked server config.", 0)
  end
  cleanup()

  print("Nexus installer")
  print("Source: " .. opts.base)
  print("Fetching install manifest...")
  local raw, err = httpGet(opts.base .. "/" .. MANIFEST)
  if not raw then error("Cannot download " .. MANIFEST .. ": " .. err, 0) end
  local manifest = textutils.unserializeJSON(raw)
  if type(manifest) ~= "table" or manifest.manifest_format ~= 1 or type(manifest.files) ~= "table" then
    error("Unsupported or invalid install manifest.", 0)
  end

  -- Build and validate the plan.
  local plan = {}
  local function addGroup(group, tbl)
    if tbl == nil then return end
    if type(tbl) ~= "table" then error("Manifest group '" .. group .. "' is invalid.", 0) end
    for path, hash in pairs(tbl) do
      if not validPath(path, group) then error("Manifest has a forbidden path: " .. tostring(path), 0) end
      if not validHash(hash) then error("Manifest has an invalid SHA-256 for " .. path, 0) end
      plan[#plan + 1] = { path = path, hash = hash:lower(), group = group,
        target = (group == "tests") and ("nexus/" .. path) or path }
    end
  end
  addGroup("files", manifest.files)
  addGroup("config", manifest.config)
  if opts.tests then addGroup("tests", manifest.tests) end
  table.sort(plan, function(a, b) return a.path < b.path end)
  if #plan == 0 then error("The manifest lists no files.", 0) end
  local shaHash
  for _, item in ipairs(plan) do if item.path == SHA_PATH then shaHash = item.hash end end
  if not shaHash then error("The manifest does not contain " .. SHA_PATH .. ".", 0) end

  -- Config files are created only when missing.
  local items, kept = {}, 0
  for _, item in ipairs(plan) do
    if fs.exists(item.target) and fs.isDir(item.target) then
      error("Cannot install: /" .. item.target .. " is a directory.", 0)
    end
    if item.group == "config" and fs.exists(item.target) then
      item.keep = true; kept = kept + 1
    else
      items[#items + 1] = item
    end
  end

  local existing = fs.exists("nexus/core/main.lua")
  print(("%d files%s%s."):format(#items,
    existing and ", updating an existing Nexus install" or "",
    kept > 0 and (", keeping " .. kept .. " local config file(s)") or ""))
  if not opts.yes then
    write("Continue? (y/N) ")
    local answer = (read() or ""):lower()
    if answer ~= "y" and answer ~= "yes" then
      print("Cancelled. Nothing was changed.")
      return false
    end
  end

  -- SHA-256 comes from the repository itself; its own digest must match the manifest.
  print("Preparing SHA-256...")
  local shaSource, shaErr = httpGet(opts.base .. "/" .. SHA_PATH)
  if not shaSource then error("Cannot download " .. SHA_PATH .. ": " .. shaErr, 0) end
  local shaChunk, loadErr = load(shaSource, "=sha256", "t", _G)
  if not shaChunk then error("sha256.lua is invalid: " .. tostring(loadErr), 0) end
  local sha = shaChunk()
  if type(sha) ~= "table" or type(sha.digest) ~= "function" then error("sha256.lua has an unexpected format.", 0) end
  if sha.digest(shaSource) ~= shaHash then error("sha256.lua does not match the manifest (corrupted download?).", 0) end

  -- Download and verify everything into staging. Nothing is installed yet.
  local total = 0
  for index, item in ipairs(items) do
    print(("[%d/%d] %s"):format(index, #items, item.path))
    local body, getErr = httpGet(opts.base .. "/" .. item.path)
    if not body then error("Download failed for " .. item.path .. ": " .. getErr, 0) end
    if sha.digest(body) ~= item.hash then
      error("Hash mismatch for " .. item.path .. ". The manifest and files are out of sync (or GitHub cache is stale); retry in a few minutes.", 0)
    end
    writeFile(STAGE .. "/" .. item.path, body)
    item.size = #body
    total = total + #body
  end
  local free = fs.getFreeSpace("/")
  if type(free) == "number" and free < total + 4096 then
    error(("Not enough disk space: need about %d more bytes."):format(total + 4096 - free), 0)
  end

  -- Keep a copy of a foreign startup.lua.
  local newStartup = readFile(STAGE .. "/startup.lua")
  local oldStartup = readFile("startup.lua")
  local startupBackup = false
  if newStartup and oldStartup and oldStartup ~= newStartup then
    writeFile("startup.lua.bak", oldStartup)
    startupBackup = true
  end

  -- Install with backup and rollback.
  local journal = {}
  for _, item in ipairs(items) do
    local hadOld = fs.exists(item.target) and not fs.isDir(item.target)
    if hadOld then copyFile(item.target, BACKUP .. "/" .. item.target) end
    journal[#journal + 1] = { path = item.target, had = hadOld }
  end
  local ok, installErr = pcall(function()
    for _, item in ipairs(items) do copyFile(STAGE .. "/" .. item.path, item.target) end
    for _, item in ipairs(items) do
      if sha.digest(readFile(item.target) or "") ~= item.hash then
        error("Post-install verification failed: " .. item.target, 0)
      end
    end
  end)
  if not ok then
    print("Install failed, restoring previous files...")
    for i = #journal, 1, -1 do
      local e = journal[i]
      if fs.exists(e.path) then fs.delete(e.path) end
      if e.had then copyFile(BACKUP .. "/" .. e.path, e.path) end
    end
    error(tostring(installErr) .. " (previous state restored)", 0)
  end

  -- Point the updater at the repository we installed from.
  local createdUpdateJson = false
  for _, item in ipairs(items) do
    if item.path == "nexus/system/update.json" then createdUpdateJson = true end
  end
  local cfgRaw = readFile("nexus/system/update.json")
  local cfg = cfgRaw and textutils.unserializeJSON(cfgRaw)
  if type(cfg) == "table" then
    local baseUrl = tostring(cfg.base_url or "")
    if (createdUpdateJson and baseUrl ~= opts.base) or baseUrl:find("OWNER/REPOSITORY", 1, true) then
      cfg.base_url = opts.base
      cfg.manifest_path = cfg.manifest_path or "manifests/stable.json"
      local wrote = pcall(writeFile, "nexus/system/update.json", textutils.serializeJSON(cfg))
      if wrote then print("Updater source set to " .. opts.base) end
    end
  end

  -- Make the `nexus` command work right away (startup.lua does it on every boot).
  if shell and shell.path and shell.setPath then
    local current = shell.path()
    if not (":" .. current .. ":"):find(":/nexus/bin:", 1, true) then
      shell.setPath(current .. ":/nexus/bin")
    end
  end

  cleanup()
  print("")
  print(("Installed %d files (%d bytes)."):format(#items, total))
  if startupBackup then print("Your previous startup.lua was saved as /startup.lua.bak") end
  print("Next:")
  print("  nexus help                  list commands")
  print("  nexus network init          on the Main Server")
  print("  nexus join                  on every other computer (floppy)")
  print("  lua /nexus/updater/update.lua   update later")
  print("Run `reboot` to start Nexus Core at boot.")
  return true
end

local opts, parseErr = parseArgs(args)
if not opts then
  printError(parseErr)
  for _, line in ipairs(HELP) do print(line) end
  return
end
if opts.help then
  for _, line in ipairs(HELP) do print(line) end
  return
end

local ok, err = pcall(run, opts)
if not ok then
  cleanup()
  printError(tostring(err))
  print("Installation did not complete.")
end
