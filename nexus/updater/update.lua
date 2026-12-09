-- Commit-pinned Nexus updater. Run with: lua /nexus/updater/update.lua
local CONFIG = "/nexus/system/update.json"
local STATE = "/nexus/system/installed.json"
local JOURNAL = "/nexus/updater/journal.json"
local STAGE = "/nexus/updater/staging"
local BACKUP = "/nexus/updater/backup"
local DEFAULT_REPOSITORY = "artinuwq/nexus-mesh"

local function read(path)
  if not fs.exists(path) or fs.isDir(path) then return nil end
  local h=fs.open(path,"r"); if not h then return nil end
  local s=h.readAll(); h.close(); return s
end
local function write(path,value)
  local dir=fs.getDir(path); if dir~="" then fs.makeDir(dir) end
  local h=fs.open(path,"w"); if not h then error("Cannot write "..path) end
  h.write(value); h.close()
end
local function json(path,fallback)
  local raw=read(path); if not raw then return fallback end
  local ok,value=pcall(textutils.unserializeJSON,raw)
  if not ok or type(value)~="table" then error("Invalid JSON: "..path) end
  return value
end
local function safePath(path)
  if type(path)~="string" or path=="" or path:find("%z") or path:find("\\",1,true) or path:sub(1,1)=="/" then return false end
  for part in path:gmatch("[^/]+") do if part==".." or part=="." then return false end end
  if path=="startup.lua" or path=="nexus/updater/update.lua" or path=="nexus/updater/sha256.lua" then return false end
  if path:match("^nexus/system/") or path:match("^nexus/updater/") then return false end
  return true
end
local function httpGet(url)
  if not http or not http.get then error("HTTP API is disabled") end
  local last="unknown error"
  for attempt=1,3 do
    local response,err=http.get(url,nil,true)
    if response then
      local body=response.readAll(); response.close()
      if type(body)=="string" and body~="" then return body end
      last="empty response"
    else last=tostring(err) end
    if attempt<3 then sleep(1) end
  end
  error("HTTP request failed: "..last)
end
local function ensureParent(path) local d=fs.getDir(path); if d~="" then fs.makeDir(d) end end
local function copyFile(from,to)
  ensureParent(to); if fs.exists(to) then fs.delete(to) end; fs.copy(from,to)
end
local function safeWriteState(state)
  local temp=STATE..".new"
  write(temp,textutils.serializeJSON(state))
  if fs.exists(STATE) then fs.delete(STATE) end
  fs.move(temp,STATE)
end
local function recover()
  local j=json(JOURNAL,nil)
  if not j or j.status~="installing" then return end
  print("[Nexus Updater] Recovering interrupted update...")
  for i=#(j.entries or {}),1,-1 do
    local e=j.entries[i]
    if e.had_old and fs.exists(e.backup) then if fs.exists(e.path) then fs.delete(e.path) end; copyFile(e.backup,e.path)
    elseif not e.had_old and fs.exists(e.path) then fs.delete(e.path) end
  end
  if j.had_state and j.state_backup and fs.exists(j.state_backup) then
    if fs.exists(STATE) then fs.delete(STATE) end; copyFile(j.state_backup,STATE)
  elseif not j.had_state and fs.exists(STATE) then fs.delete(STATE) end
  fs.delete(JOURNAL); print("[Nexus Updater] Previous state restored.")
end
local function main()
  recover()
  local cfg=json(CONFIG,nil); if not cfg then error("Missing update config: "..CONFIG) end
  local branch=cfg.branch or "main"
  if type(branch)~="string" or not branch:match("^[%w%._%-/]+$") then error("Invalid update branch") end
  local legacyBase=type(cfg.base_url)=="string" and cfg.base_url:gsub("/+$","") or ""
  if legacyBase:sub(-#branch)==branch and legacyBase:sub(-#branch-1,-#branch-1)=="/" then
    legacyBase=legacyBase:sub(1,#legacyBase-#branch-1):gsub("/+$","")
  end
  local repository=cfg.repository or legacyBase:match("^https://raw%.githubusercontent%.com/([%w%-_.]+/[%w%-_.]+)$") or DEFAULT_REPOSITORY
  if type(repository)~="string" or not repository:match("^[%w%-_.]+/[%w%-_.]+$") then error("Invalid repository") end
  local state=json(STATE,{})
  local api="https://api.github.com/repos/"..repository.."/commits/"..branch
  print("[Nexus Updater] Checking "..repository.." @ "..branch.."...")
  local response=textutils.unserializeJSON(httpGet(api))
  local commit=type(response)=="table" and response.sha or nil
  if type(commit)~="string" or #commit~=40 or not commit:match("^[0-9a-fA-F]+$") then error("GitHub API returned an invalid commit response") end
  commit=commit:lower()
  if state.installed_commit==commit and state.repository==repository and state.branch==branch then
    print("[Nexus Updater] Already up to date."); return false
  end
  local base=cfg.base_url
  if type(base)~="string" or not base:match("^https://") then error("base_url must be HTTPS") end
  -- Legacy base_url ended in the moving branch. Remove that suffix before pinning.
  base=legacyBase
  local pinned=base.."/"..commit
  local manifestPath=cfg.manifest_path or "manifests/stable.json"
  if type(manifestPath)~="string" or manifestPath:sub(1,1)=="/" or manifestPath:find("..",1,true) then error("Invalid manifest_path") end
  print("[Nexus Updater] Fetching manifest for "..commit:sub(1,7).."...")
  local manifest=textutils.unserializeJSON(httpGet(pinned.."/"..manifestPath))
  if type(manifest)~="table" or manifest.manifest_format~=1 or type(manifest.files)~="table" then error("Unsupported manifest") end
  local device=json("/nexus/system/device.json",{})
  local profile=type(device.profile)=="string" and device.profile or "generic"
  local function wanted(path) local p=path:match("^profiles/([^/]+)/"); return p==nil or p==profile end
  local plan={}
  for path,entry in pairs(manifest.files) do
    if not safePath(path) then error("Manifest contains protected/invalid path: "..tostring(path)) end
    if type(entry)~="string" and entry~=true then error("Invalid manifest entry: "..path) end
    if wanted(path) then plan[#plan+1]={path=path} end
  end
  table.sort(plan,function(a,b)return a.path<b.path end)
  if #plan==0 then error("Manifest lists no update files") end
  fs.delete(STAGE); fs.delete(BACKUP); fs.makeDir(STAGE); fs.makeDir(BACKUP)
  for _,item in ipairs(plan) do
    print("Downloading "..item.path)
    write(STAGE.."/"..item.path,httpGet(pinned.."/"..item.path))
  end
  local stateBackup=BACKUP.."/installed.json"; local hadState=fs.exists(STATE)
  if hadState then copyFile(STATE,stateBackup) end
  local journal={status="installing",entries={},had_state=hadState,state_backup=stateBackup}
  for _,item in ipairs(plan) do
    local backup=BACKUP.."/"..item.path; local had=fs.exists(item.path) and not fs.isDir(item.path)
    if had then copyFile(item.path,backup) end
    journal.entries[#journal.entries+1]={path=item.path,backup=backup,had_old=had}
  end
  write(JOURNAL,textutils.serializeJSON(journal))
  local ok,err=pcall(function()
    for _,item in ipairs(plan) do copyFile(STAGE.."/"..item.path,item.path) end
    for _,item in ipairs(plan) do assert(read(item.path)==read(STAGE.."/"..item.path),"Post-install verification failed: "..item.path) end
    safeWriteState({repository=repository,branch=branch,installed_commit=commit,channel=manifest.channel or "stable"})
  end)
  if not ok then print("[Nexus Updater] Install failed: "..tostring(err)); recover(); error("Update rolled back") end
  fs.delete(JOURNAL); fs.delete(STAGE); fs.delete(BACKUP)
  print("[Nexus Updater] Update complete at "..commit..". Restart the device if required.")
  return true
end
local ok,result=pcall(main)
if not ok then printError(tostring(result)); print("No update was committed unless installation completed."); return "failed" end
return result and "updated" or "current"
