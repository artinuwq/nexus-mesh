-- Minimal offline CC:Tweaked simulator used to exercise Nexus without Minecraft.
-- Runs on a desktop Lua 5.2/5.3 (with bit32). It is NOT CC:Tweaked: it models
-- only what Nexus uses (fs, textutils JSON, os/timers, parallel, rednet,
-- peripheral/disk, read/print). Passing here is not proof of in-game behaviour.
local Sim = {}
Sim.__index = Sim

local unpack = table.unpack or unpack
local pack = table.pack or function(...) return { n = select("#", ...), ... } end

-- ------------------------------------------------------------------ util ----

local function deepcopy(value)
  if type(value) ~= "table" then return value end
  local out = {}
  for k, v in pairs(value) do out[deepcopy(k)] = deepcopy(v) end
  return out
end

local function normalize(path)
  local parts = {}
  for part in tostring(path):gmatch("[^/]+") do
    if part == ".." then
      if #parts == 0 then error(path .. ": Invalid Path", 3) end
      parts[#parts] = nil
    elseif part ~= "." then
      parts[#parts + 1] = part
    end
  end
  return table.concat(parts, "/")
end

-- ----------------------------------------------------------------- store ----

local Store = {}
Store.__index = Store

local function newStore(capacity, readOnly)
  return setmetatable({ files = {}, dirs = { [""] = true }, capacity = capacity, readOnly = readOnly }, Store)
end

function Store:used(except)
  local total = 0
  for path, content in pairs(self.files) do
    if path ~= except then total = total + #content end
  end
  return total
end

function Store:free()
  if not self.capacity then return 2 ^ 31 end
  return math.max(0, self.capacity - self:used())
end

-- A floppy disk shared between computers.
function Sim.newDisk(options)
  options = options or {}
  local disk = {
    store = newStore(options.capacity or 125000, options.readOnly),
    id = options.id or math.random(1, 9999),
    label = options.label,
    kind = options.kind or "floppy"
  }
  return disk
end

-- -------------------------------------------------------------- JSON ----

local function isArray(t)
  local count, max = 0, 0
  for k in pairs(t) do
    if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then return false end
    count = count + 1
    if k > max then max = k end
  end
  return count == max
end

local escapes = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function encodeJson(value)
  local kind = type(value)
  if kind == "nil" then return "null" end
  if kind == "boolean" then return tostring(value) end
  if kind == "number" then
    if value % 1 == 0 and math.abs(value) < 2 ^ 53 then return string.format("%d", value) end
    return string.format("%.14g", value)
  end
  if kind == "string" then
    return '"' .. value:gsub('[%c"\\]', function(c)
      return escapes[c] or string.format("\\u%04x", c:byte())
    end) .. '"'
  end
  if kind == "table" then
    local out = {}
    if next(value) == nil or isArray(value) then
      for i = 1, #value do out[i] = encodeJson(value[i]) end
      return "[" .. table.concat(out, ",") .. "]"
    end
    local keys = {}
    for k in pairs(value) do
      if type(k) ~= "string" then error("JSON object keys must be strings", 0) end
      keys[#keys + 1] = k
    end
    table.sort(keys)
    for _, k in ipairs(keys) do out[#out + 1] = encodeJson(k) .. ":" .. encodeJson(value[k]) end
    return "{" .. table.concat(out, ",") .. "}"
  end
  error("Unsupported JSON value: " .. kind, 0)
end

local function decodeJson(text)
  local pos = 1
  local function ws() pos = text:find("%S", pos) or #text + 1 end
  local function fail(msg) error("JSON: " .. msg .. " at " .. pos, 0) end
  local parseValue

  local function parseString()
    local out = {}
    pos = pos + 1
    while true do
      local c = text:sub(pos, pos)
      if c == "" then fail("unterminated string") end
      if c == '"' then pos = pos + 1; return table.concat(out) end
      if c == "\\" then
        local n = text:sub(pos + 1, pos + 1)
        local map = { n = "\n", r = "\r", t = "\t", b = "\b", f = "\f", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
        if n == "u" then
          local hex = text:sub(pos + 2, pos + 5)
          if not hex:match("^%x%x%x%x$") then fail("bad escape") end
          out[#out + 1] = string.char(tonumber(hex, 16) % 256)
          pos = pos + 6
        elseif map[n] then
          out[#out + 1] = map[n]; pos = pos + 2
        else fail("bad escape") end
      else
        out[#out + 1] = c; pos = pos + 1
      end
    end
  end

  function parseValue()
    ws()
    local c = text:sub(pos, pos)
    if c == "{" then
      local obj = {}
      pos = pos + 1; ws()
      if text:sub(pos, pos) == "}" then pos = pos + 1; return obj end
      while true do
        ws()
        if text:sub(pos, pos) ~= '"' then fail("expected key") end
        local key = parseString(); ws()
        if text:sub(pos, pos) ~= ":" then fail("expected ':'") end
        pos = pos + 1
        obj[key] = parseValue(); ws()
        local d = text:sub(pos, pos); pos = pos + 1
        if d == "}" then return obj end
        if d ~= "," then fail("expected ',' or '}'") end
      end
    elseif c == "[" then
      local arr = {}
      pos = pos + 1; ws()
      if text:sub(pos, pos) == "]" then pos = pos + 1; return arr end
      while true do
        arr[#arr + 1] = parseValue(); ws()
        local d = text:sub(pos, pos); pos = pos + 1
        if d == "]" then return arr end
        if d ~= "," then fail("expected ',' or ']'") end
      end
    elseif c == '"' then return parseString()
    elseif text:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
    elseif text:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
    elseif text:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
    else
      local num = text:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
      if not num or num == "" then fail("unexpected character") end
      pos = pos + #num
      return tonumber(num)
    end
  end

  local value = parseValue()
  ws()
  if pos <= #text then fail("trailing data") end
  return value
end

-- -------------------------------------------------------------- Sim core ----

function Sim.new()
  local self = setmetatable({}, Sim)
  self.now = 0
  self.epoch0 = 1760000000000
  self.computers = {}
  self.scheduled = {}
  self.blocked = {}
  self.seq = 0
  return self
end

function Sim:epoch(kind)
  if kind == "ingame" then return math.floor(self.now * 1000 * 72 / 1000) * 1000 end
  return self.epoch0 + math.floor(self.now * 1000)
end

function Sim:schedule(delay, computer, event)
  self.seq = self.seq + 1
  self.scheduled[#self.scheduled + 1] = { at = self.now + delay, seq = self.seq, computer = computer, event = event }
end

function Sim:blockLink(a, b, blocked)
  self.blocked[a .. ":" .. b] = blocked or nil
  self.blocked[b .. ":" .. a] = blocked or nil
end

function Sim:text(computer)
  return table.concat(computer.out)
end

function Sim:clearText(computer) computer.out = {} end

function Sim:newComputer(id, options)
  options = options or {}
  local sim = self
  local c = {
    id = id, label = options.label, root = newStore(nil), mounts = {}, tasks = {},
    peripherals = {}, openModems = {}, nextTimer = 1, canceled = {}, inputs = {}, out = {}, sim = sim
  }
  self.computers[id] = c
  local env = {}
  c.env = env

  -- ---- plain Lua pieces
  for _, name in ipairs({ "assert", "error", "ipairs", "pairs", "pcall", "xpcall", "select", "tonumber",
    "tostring", "type", "next", "rawget", "rawset", "rawequal", "setmetatable", "getmetatable",
    "string", "table", "math", "coroutine", "bit32" }) do
    env[name] = _G[name]
  end
  env.unpack = unpack
  env._G = env

  -- ---- filesystem
  local function resolve(path)
    local n = normalize(path)
    for mountPath, store in pairs(c.mounts) do
      if n == mountPath then return store, "", n end
      if n:sub(1, #mountPath + 1) == mountPath .. "/" then return store, n:sub(#mountPath + 2), n end
    end
    return c.root, n, n
  end
  local function parentOf(rel) return (rel:match("^(.*)/[^/]*$")) or "" end

  local fsapi = {}
  function fsapi.combine(...)
    local parts = {}
    for _, p in ipairs({ ... }) do parts[#parts + 1] = p end
    return normalize(table.concat(parts, "/"))
  end
  function fsapi.getName(path)
    local n = normalize(path)
    if n == "" then return "root" end
    return n:match("([^/]*)$")
  end
  function fsapi.getDir(path)
    local n = normalize(path)
    if n == "" then return ".." end
    return (n:match("^(.*)/[^/]*$")) or ""
  end
  function fsapi.exists(path)
    local s, rel = resolve(path)
    return s.files[rel] ~= nil or s.dirs[rel] == true
  end
  function fsapi.isDir(path)
    local s, rel = resolve(path)
    return s.dirs[rel] == true
  end
  function fsapi.isReadOnly(path)
    local s = resolve(path)
    return s.readOnly == true
  end
  function fsapi.getSize(path)
    local s, rel = resolve(path)
    if s.files[rel] then return #s.files[rel] end
    if s.dirs[rel] then return 0 end
    error("/" .. normalize(path) .. ": No such file", 2)
  end
  function fsapi.getFreeSpace(path)
    local s = resolve(path)
    return s:free()
  end
  function fsapi.makeDir(path)
    local s, rel, n = resolve(path)
    if s.readOnly then error("/" .. n .. ": Access denied", 2) end
    if s.files[rel] then error("/" .. n .. ": File exists", 2) end
    local acc = ""
    for part in rel:gmatch("[^/]+") do
      acc = acc == "" and part or (acc .. "/" .. part)
      if s.files[acc] then error("/" .. n .. ": File exists", 2) end
      s.dirs[acc] = true
    end
  end
  function fsapi.list(path)
    local s, rel, n = resolve(path)
    if not s.dirs[rel] then error("/" .. n .. ": Not a directory", 2) end
    local seen, out = {}, {}
    local prefix = rel == "" and "" or (rel .. "/")
    local function consider(key)
      if key ~= "" and key:sub(1, #prefix) == prefix then
        local first = key:sub(#prefix + 1):match("^[^/]+")
        if first and not seen[first] then seen[first] = true; out[#out + 1] = first end
      end
    end
    for key in pairs(s.files) do consider(key) end
    for key in pairs(s.dirs) do consider(key) end
    table.sort(out)
    return out
  end
  local function removeTree(s, rel)
    s.files[rel] = nil
    local prefix = rel .. "/"
    for key in pairs(s.files) do if key:sub(1, #prefix) == prefix then s.files[key] = nil end end
    for key in pairs(s.dirs) do if key == rel or key:sub(1, #prefix) == prefix then s.dirs[key] = nil end end
  end
  function fsapi.delete(path)
    local s, rel, n = resolve(path)
    if s.readOnly then error("/" .. n .. ": Access denied", 2) end
    if rel == "" then error("/" .. n .. ": Access denied", 2) end
    removeTree(s, rel)
  end
  local function collect(s, rel)
    local items = {}
    if s.files[rel] then items[#items + 1] = { rel = "", content = s.files[rel] } end
    local prefix = rel .. "/"
    for key, content in pairs(s.files) do
      if key:sub(1, #prefix) == prefix then items[#items + 1] = { rel = key:sub(#prefix), content = content } end
    end
    local dirs = {}
    if s.dirs[rel] then dirs[#dirs + 1] = "" end
    for key in pairs(s.dirs) do
      if key:sub(1, #prefix) == prefix then dirs[#dirs + 1] = key:sub(#prefix) end
    end
    return items, dirs
  end
  local function transfer(from, to, remove, depth)
    local fs_, frel, fn = resolve(from)
    local ts, trel, tn = resolve(to)
    if not (fs_.files[frel] or fs_.dirs[frel]) then error("/" .. fn .. ": No such file", depth) end
    if ts.files[trel] or ts.dirs[trel] then error("/" .. tn .. ": File exists", depth) end
    if ts.readOnly or (remove and fs_.readOnly) then error("/" .. tn .. ": Access denied", depth) end
    local items, dirs = collect(fs_, frel)
    local size = 0
    for _, item in ipairs(items) do size = size + #item.content end
    if ts.capacity and ts:used() + size > ts.capacity then error("/" .. tn .. ": Out of space", depth) end
    local acc = ""
    for part in parentOf(trel):gmatch("[^/]+") do
      acc = acc == "" and part or (acc .. "/" .. part); ts.dirs[acc] = true
    end
    for _, d in ipairs(dirs) do ts.dirs[trel .. d] = true end
    for _, item in ipairs(items) do ts.files[trel .. item.rel] = item.content end
    if remove then removeTree(fs_, frel) end
  end
  function fsapi.move(from, to) transfer(from, to, true, 3) end
  function fsapi.copy(from, to) transfer(from, to, false, 3) end

  function fsapi.open(path, mode)
    local s, rel, n = resolve(path)
    mode = (mode or "r"):gsub("b", "")
    if mode == "r" then
      local content = s.files[rel]
      if content == nil then return nil, "/" .. n .. ": No such file" end
      local pos, closed = 1, false
      local h = {}
      function h.readAll()
        if closed then error("attempt to use a closed file", 2) end
        local r = content:sub(pos); pos = #content + 1; return r
      end
      function h.readLine()
        if pos > #content then return nil end
        local e = content:find("\n", pos, true)
        local line = content:sub(pos, (e or #content + 1) - 1)
        pos = (e or #content) + 1
        return (line:gsub("\r$", ""))
      end
      function h.close() closed = true end
      return h
    end
    if mode ~= "w" and mode ~= "a" then error("Unsupported mode", 2) end
    if s.readOnly then return nil, "/" .. n .. ": Access denied" end
    if s.dirs[rel] then return nil, "/" .. n .. ": Cannot write to directory" end
    if not s.dirs[parentOf(rel)] then return nil, "/" .. n .. ": No such file" end
    if mode == "w" then s.files[rel] = "" else s.files[rel] = s.files[rel] or "" end
    local h, closed = {}, false
    function h.write(text)
      if closed then error("attempt to use a closed file", 2) end
      text = tostring(text)
      local current = s.files[rel] or ""
      if s.capacity and s:used(rel) + #current + #text > s.capacity then error("Out of space", 2) end
      s.files[rel] = current .. text
    end
    function h.writeLine(text) h.write(tostring(text) .. "\n") end
    function h.flush() end
    function h.close() closed = true end
    return h
  end
  env.fs = fsapi

  -- ---- computer-local file loading
  local function loadChunk(path)
    local s, rel = resolve(path)
    local src = s.files[rel]
    if not src then return nil, path .. ": File not found" end
    return load(src, "@" .. path, "t", env)
  end
  env.loadstring = function(src, name) return load(src, name, "t", env) end
  env.load = function(src, name, mode, e) return load(src, name, mode or "t", e or env) end
  env.loadfile = loadChunk
  env.dofile = function(path)
    local fn, err = loadChunk(path)
    if not fn then error(err, 2) end
    return fn()
  end

  -- ---- textutils
  env.textutils = {
    serializeJSON = function(value) return encodeJson(value) end,
    unserializeJSON = function(text)
      if type(text) ~= "string" then error("bad argument #1 (string expected)", 2) end
      local ok, value = pcall(decodeJson, text)
      if not ok then return nil, value end
      return value
    end
  }

  -- ---- events / time
  local function currentTask() return c.current end
  local function pullEventRaw(filter)
    return coroutine.yield(filter)
  end
  env.os = {
    epoch = function(kind) return sim:epoch(kind) end,
    clock = function() return sim.now end,
    time = function() return (sim.now * 20) % 24 end,
    day = function() return 1 + math.floor(sim.now / 1200) end,
    date = os.date,
    getComputerID = function() return c.id end,
    getComputerLabel = function() return c.label end,
    setComputerLabel = function(label) c.label = label end,
    version = function() return "CraftOS 1.9 (sim)" end,
    pullEventRaw = pullEventRaw,
    pullEvent = function(filter)
      local ev = pack(pullEventRaw(filter))
      if ev[1] == "terminate" then error("Terminated", 0) end
      return unpack(ev, 1, ev.n)
    end,
    startTimer = function(t)
      local id = c.nextTimer; c.nextTimer = id + 1
      sim:schedule(math.max(t, 0.05), c, { "timer", id })
      return id
    end,
    cancelTimer = function(id) c.canceled[id] = true end,
    queueEvent = function(...) sim:schedule(0, c, pack(...)) end,
    shutdown = function() error("shutdown", 0) end,
    reboot = function() error("reboot", 0) end
  }
  env.os.sleep = function(t)
    local id = env.os.startTimer(t or 0)
    repeat
      local _, got = env.os.pullEvent("timer")
    until got == id
  end
  env.sleep = env.os.sleep

  -- ---- parallel (mirrors CC's implementation)
  local function runUntilLimit(routines, limit)
    local count = #routines
    local living = count
    local filters = {}
    local eventData = { n = 0 }
    while true do
      for n = 1, count do
        local r = routines[n]
        if r then
          if filters[r] == nil or filters[r] == eventData[1] or eventData[1] == "terminate" then
            local ok, param = coroutine.resume(r, unpack(eventData, 1, eventData.n))
            if not ok then error(param, 0) end
            filters[r] = param
            if coroutine.status(r) == "dead" then
              routines[n] = nil; living = living - 1
              if living <= limit then return n end
            end
          end
        end
      end
      for n = 1, count do
        local r = routines[n]
        if r and coroutine.status(r) == "dead" then
          routines[n] = nil; living = living - 1
          if living <= limit then return n end
        end
      end
      eventData = pack(pullEventRaw())
    end
  end
  local function create(...)
    local routines = {}
    for i, fn in ipairs({ ... }) do routines[i] = coroutine.create(fn) end
    return routines
  end
  env.parallel = {
    waitForAny = function(...) local r = create(...); return runUntilLimit(r, #r - 1) end,
    waitForAll = function(...) local r = create(...); return runUntilLimit(r, 0) end
  }

  -- ---- terminal I/O
  local function emit(text) c.out[#c.out + 1] = text end
  env.print = function(...)
    local parts = pack(...)
    for i = 1, parts.n do parts[i] = tostring(parts[i]) end
    emit(table.concat(parts, "\t", 1, parts.n) .. "\n")
  end
  env.write = function(text) emit(tostring(text)) end
  env.printError = function(...)
    local parts = pack(...)
    for i = 1, parts.n do parts[i] = tostring(parts[i]) end
    emit("[error] " .. table.concat(parts, "\t", 1, parts.n) .. "\n")
  end
  env.read = function()
    if #c.inputs == 0 then error("simulator: program asked for input but none was scripted", 2) end
    local line = table.remove(c.inputs, 1)
    emit(line .. "\n")
    return line
  end

  -- ---- peripherals
  env.peripheral = {
    getNames = function()
      local names = {}
      for name in pairs(c.peripherals) do names[#names + 1] = name end
      table.sort(names)
      return names
    end,
    getType = function(name)
      local p = c.peripherals[name]
      return p and p.type or nil
    end,
    hasType = function(name, kind)
      local p = c.peripherals[name]
      if not p then return nil end
      return p.type == kind
    end,
    isPresent = function(name) return c.peripherals[name] ~= nil end
  }
  local function drive(name)
    local p = c.peripherals[name]
    if not p or p.type ~= "drive" then error("No drive peripheral '" .. tostring(name) .. "'", 3) end
    return p
  end
  env.disk = {
    isPresent = function(name) return drive(name).disk ~= nil end,
    hasData = function(name) local d = drive(name).disk; return d ~= nil and d.kind == "floppy" end,
    getMountPath = function(name) local p = drive(name); return p.disk and p.disk.kind == "floppy" and p.mount or nil end,
    getID = function(name) local d = drive(name).disk; return d and d.kind == "floppy" and d.id or nil end,
    getLabel = function(name) local d = drive(name).disk; return d and d.label or nil end
  }

  -- ---- rednet
  local function deliver(target, senderId, message, protocol)
    if not target.openModems.any then return end
    if sim.blocked[senderId .. ":" .. target.id] then return end
    sim:schedule(0.05, target, { "rednet_message", senderId, deepcopy(message), protocol })
  end
  env.rednet = {
    open = function(name)
      local p = c.peripherals[name]
      if not p or p.type ~= "modem" then error("No such modem: " .. tostring(name), 2) end
      c.openModems[name] = true; c.openModems.any = true
    end,
    isOpen = function() return c.openModems.any == true end,
    send = function(recipient, message, protocol)
      if not c.openModems.any then return false end
      local target = sim.computers[recipient]
      if target then deliver(target, c.id, message, protocol) end
      return true
    end,
    broadcast = function(message, protocol)
      if not c.openModems.any then return false end
      for id, target in pairs(sim.computers) do
        if id ~= c.id then deliver(target, c.id, message, protocol) end
      end
      return true
    end,
    receive = function(protocolFilter, timeout)
      local timer = timeout and env.os.startTimer(timeout) or nil
      while true do
        local ev = pack(env.os.pullEvent())
        if ev[1] == "rednet_message" then
          if protocolFilter == nil or ev[4] == protocolFilter then
            if timer then env.os.cancelTimer(timer) end
            return ev[2], ev[3], ev[4]
          end
        elseif ev[1] == "timer" and ev[2] == timer then
          return nil
        end
      end
    end
  }

  -- ---- shell (just enough for startup.lua)
  c.shellPath = ".:/rom/programs"
  c.shellRuns = {}
  env.shell = {
    path = function() return c.shellPath end,
    setPath = function(p) c.shellPath = p end,
    run = function(...) c.shellRuns[#c.shellRuns + 1] = { ... }; return true end
  }

  return c
end

-- --------------------------------------------------- hardware / files ----

function Sim:addModem(computer, name)
  computer.peripherals[name or "top"] = { type = "modem" }
end

function Sim:addDrive(computer, name, mountName)
  computer.peripherals[name] = { type = "drive", mount = mountName }
  return name
end

function Sim:insertDisk(computer, driveName, disk)
  local p = computer.peripherals[driveName]
  assert(p and p.type == "drive", "no such drive")
  if not p.mount then
    local n = 0
    repeat
      n = n + 1
      p.mount = n == 1 and "disk" or ("disk" .. n)
      local taken = computer.mounts[p.mount] ~= nil
      if taken then p.mount = nil end
    until p.mount
  end
  p.disk = disk
  if disk.kind == "floppy" then computer.mounts[p.mount] = disk.store end
end

function Sim:ejectDisk(computer, driveName)
  local p = computer.peripherals[driveName]
  if p.disk and p.mount then computer.mounts[p.mount] = nil end
  local disk = p.disk
  p.disk = nil
  return disk
end

function Sim:writeFile(computer, path, content)
  local fs = computer.env.fs
  local dir = fs.getDir(path)
  if dir ~= "" then fs.makeDir(dir) end
  local h = assert(fs.open(path, "w"))
  h.write(content); h.close()
end

function Sim:readFile(computer, path)
  local h = computer.env.fs.open(path, "r")
  if not h then return nil end
  local s = h.readAll(); h.close(); return s
end

function Sim:installHostFile(computer, hostPath, vfsPath)
  local f = assert(io.open(hostPath, "rb"))
  local data = f:read("*a"); f:close()
  self:writeFile(computer, vfsPath, data)
end

-- ------------------------------------------------------------ scheduler ----

function Sim:spawn(computer, fn, ...)
  local args = pack(...)
  local task = { computer = computer, queue = {}, done = false, fresh = true }
  task.co = coroutine.create(function() return fn(unpack(args, 1, args.n)) end)
  computer.tasks[#computer.tasks + 1] = task
  return task
end

function Sim:runProgram(computer, path, ...)
  local args = pack(...)
  return self:spawn(computer, function()
    local fn, err = computer.env.loadfile(path)
    if not fn then error(err, 0) end
    return fn(unpack(args, 1, args.n))
  end)
end

local function resumeTask(task, ...)
  local ok, result = coroutine.resume(task.co, ...)
  if coroutine.status(task.co) == "dead" then
    task.done = true
    task.ok = ok
    if not ok then task.err = result end
  else
    task.filter = result
  end
end

local function deliverReady(self)
  local progressed = false
  for _, computer in pairs(self.computers) do
    for _, task in ipairs(computer.tasks) do
      if not task.done then
        if task.fresh then
          task.fresh = false
          resumeTask(task)
          progressed = true
        else
          while #task.queue > 0 do
            local ev = table.remove(task.queue, 1)
            if task.filter == nil or ev[1] == task.filter or ev[1] == "terminate" then
              resumeTask(task, unpack(ev, 1, ev.n))
              progressed = true
              break
            end
          end
        end
      end
    end
  end
  return progressed
end

-- Runs until `untilFn()` is true. Returns true, or false + reason when the
-- virtual time limit passes or every task is idle with nothing scheduled.
function Sim:run(untilFn, maxSeconds)
  local limit = self.now + (maxSeconds or 120)
  local guard = 0
  while true do
    guard = guard + 1
    if guard > 2000000 then return false, "step limit" end
    local progressed = deliverReady(self)
    if untilFn() then return true end
    if not progressed then
      local best, bestIndex
      for i, item in ipairs(self.scheduled) do
        if not best or item.at < best.at or (item.at == best.at and item.seq < best.seq) then
          best, bestIndex = item, i
        end
      end
      if not best then return false, "idle" end
      if best.at > limit then self.now = limit; return false, "timeout" end
      table.remove(self.scheduled, bestIndex)
      self.now = math.max(self.now, best.at)
      local ev = best.event
      local drop = ev[1] == "timer" and best.computer.canceled[ev[2]]
      if not drop then
        for _, task in ipairs(best.computer.tasks) do
          if not task.done then task.queue[#task.queue + 1] = ev end
        end
      end
    end
  end
end

function Sim:kill(task)
  task.done = true
  task.ok = true
end

-- Runs a program to completion (other computers' tasks keep running meanwhile).
function Sim:runToEnd(computer, path, ...)
  local task = self:runProgram(computer, path, ...)
  local ok, reason = self:run(function() return task.done end, 300)
  if not ok then error("program did not finish: " .. tostring(reason), 2) end
  if not task.ok then error("program crashed: " .. tostring(task.err), 2) end
  return task
end

Sim.encodeJson, Sim.decodeJson = encodeJson, decodeJson
return Sim
