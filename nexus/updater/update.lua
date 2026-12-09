-- Nexus file-level updater. Run with: lua /nexus/updater/update.lua
-- It updates only paths explicitly listed in the remote manifest. It never
-- updates this updater, startup.lua, device identity, or local configuration.
local ROOT = "/"
local CONFIG = "/nexus/system/update.json"
local STATE = "/nexus/system/installed.json"
local JOURNAL = "/nexus/updater/journal.json"
local STAGE = "/nexus/updater/staging"
local BACKUP = "/nexus/updater/backup"
local sha = dofile("/nexus/updater/sha256.lua")

local function read(path)
  if not fs.exists(path) then return nil end
  local h=fs.open(path,"r"); if not h then return nil end
  local s=h.readAll(); h.close(); return s
end
local function write(path, value)
  local dir=fs.getDir(path); if dir~="" then fs.makeDir(dir) end
  local h=fs.open(path,"w"); if not h then error("Cannot write "..path) end
  h.write(value); h.close()
end
local function json(path, fallback)
  local raw=read(path); if not raw then return fallback end
  local ok, value=pcall(textutils.unserializeJSON,raw)
  if not ok or type(value)~="table" then error("Invalid JSON: "..path) end
  return value
end
local function safePath(path)
  if type(path)~="string" or path=="" or path:find("%z") then return false end
  if path:sub(1,1)=="/" or path:find("\\",1,true) then return false end
  for part in path:gmatch("[^/]+") do if part==".." or part=="." then return false end end
  if path=="startup.lua" or path=="nexus/updater/update.lua" or path=="nexus/updater/sha256.lua" then return false end
  if path:match("^nexus/system/") or path:match("^nexus/updater/") then return false end
  return true
end
local function httpGet(url)
  local response, err = http.get(url, nil, true)
  if not response then error("HTTP request failed: "..tostring(err)) end
  local body=response.readAll(); response.close(); return body
end
local function ensureParent(path) local d=fs.getDir(path); if d~="" then fs.makeDir(d) end end
local function copyFile(from,to)
  ensureParent(to)
  if fs.exists(to) then fs.delete(to) end
  fs.copy(from,to)
end

local function recover()
  local j=json(JOURNAL,nil)
  if not j or j.status~="installing" then return end
  print("[Nexus Updater] Recovering interrupted update...")
  for i=#(j.entries or {}),1,-1 do
    local e=j.entries[i]
    if e.had_old and fs.exists(e.backup) then
      if fs.exists(e.path) then fs.delete(e.path) end
      copyFile(e.backup,e.path)
    elseif not e.had_old and fs.exists(e.path) then
      fs.delete(e.path)
    end
  end
  if j.had_state and j.state_backup and fs.exists(j.state_backup) then
    if fs.exists(STATE) then fs.delete(STATE) end
    copyFile(j.state_backup, STATE)
  elseif not j.had_state and fs.exists(STATE) then
    fs.delete(STATE)
  end
  fs.delete(JOURNAL)
  print("[Nexus Updater] Previous state restored.")
end

local function main()
  recover()
  local cfg=json(CONFIG,nil); if not cfg then error("Missing update config: "..CONFIG) end
  assert(type(cfg.base_url)=="string" and cfg.base_url:match("^https://"), "base_url must be HTTPS")
  local manifestPath=cfg.manifest_path or "manifests/stable.json"
  assert(not manifestPath:find("..",1,true) and manifestPath:sub(1,1)~="/", "Invalid manifest_path")
  local base=cfg.base_url:gsub("/$","")
  print("[Nexus Updater] Fetching manifest...")
  local manifest=textutils.unserializeJSON(httpGet(base.."/"..manifestPath))
  assert(type(manifest)=="table" and manifest.manifest_format==1 and type(manifest.files)=="table", "Unsupported manifest")
  local device=json("/nexus/system/device.json",{})
  local myProfile=type(device.profile)=="string" and device.profile or "generic"
  local function wanted(path) local p=path:match("^profiles/([^/]+)/"); return p==nil or p==myProfile end
  local installed=json(STATE,{files={}})
  installed.files=installed.files or {}
  local plan={}; local count=0
  for path, expected in pairs(manifest.files) do
    assert(safePath(path), "Manifest contains protected/invalid path: "..tostring(path))
    assert(type(expected)=="string" and expected:match("^[0-9a-fA-F]+$") and #expected==64, "Invalid SHA-256 for "..path)
    if wanted(path) then
      local current=nil
      if fs.exists(path) and not fs.isDir(path) then current=sha.digest(read(path) or "") end
      if current~=expected:lower() then plan[#plan+1]={path=path,hash=expected:lower()}; count=count+1 end
    end
  end
  if count==0 then print("[Nexus Updater] Already up to date."); return false end
  print("[Nexus Updater] Files to update: "..count)
  fs.delete(STAGE); fs.delete(BACKUP); fs.makeDir(STAGE); fs.makeDir(BACKUP)
  for _, item in ipairs(plan) do
    print("Downloading "..item.path)
    local body=httpGet(base.."/"..item.path)
    if sha.digest(body)~=item.hash then error("Hash mismatch: "..item.path) end
    write(STAGE.."/"..item.path,body)
  end
  local stateBackup=BACKUP.."/installed.json"
  local hadState=fs.exists(STATE)
  if hadState then copyFile(STATE,stateBackup) end
  local journal={status="installing",entries={},had_state=hadState,state_backup=stateBackup}
  for _, item in ipairs(plan) do
    local backup=BACKUP.."/"..item.path
    local hadOld=fs.exists(item.path) and not fs.isDir(item.path)
    if hadOld then copyFile(item.path,backup) end
    journal.entries[#journal.entries+1]={path=item.path,backup=backup,had_old=hadOld}
  end
  write(JOURNAL,textutils.serializeJSON(journal))
  local ok, err=pcall(function()
    for _, item in ipairs(plan) do copyFile(STAGE.."/"..item.path,item.path) end
    for _, item in ipairs(plan) do
      assert(sha.digest(read(item.path) or "")==item.hash,"Post-install verification failed: "..item.path)
    end
    local nextState={manifest_id=manifest.manifest_id or "",channel=manifest.channel or "stable",files={}}
    for path, hash in pairs(manifest.files) do if wanted(path) then nextState.files[path]=hash:lower() end end
    write(STATE,textutils.serializeJSON(nextState))
  end)
  if not ok then
    print("[Nexus Updater] Install failed: "..tostring(err))
    recover()
    error("Update rolled back")
  end
  fs.delete(JOURNAL); fs.delete(STAGE); fs.delete(BACKUP)
  print("[Nexus Updater] Update complete. Restart the device if required.")
  return true
end

-- Returns "updated", "current" or "failed" (used by `nexus update`).
local ok, result=pcall(main)
if not ok then
  printError(tostring(result)); print("No update was committed unless installation completed.")
  return "failed"
end
return result and "updated" or "current"
