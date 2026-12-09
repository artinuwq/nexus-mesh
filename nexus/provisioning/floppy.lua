-- CC:Tweaked floppy disk access. Mount paths are always taken from the disk API
-- at run time (disk.getMountPath); "/disk" is never assumed.
local Floppy = {}

-- CC accounts a minimum size per file; keep headroom beyond the raw byte count.
Floppy.SPACE_MARGIN = 512

local function isDrive(name)
  if peripheral.hasType then return peripheral.hasType(name, "drive") end
  local types = { peripheral.getType(name) }
  for _, kind in ipairs(types) do
    if kind == "drive" then return true end
  end
  return false
end

-- Returns drives, issues
--   drives: { {name, mount, id, label} } for drives holding a floppy disk
--   issues: human-readable notes about drives that cannot be used
function Floppy.scan()
  local drives, issues = {}, {}
  for _, name in ipairs(peripheral.getNames()) do
    if isDrive(name) then
      if not disk.isPresent(name) then
        issues[#issues + 1] = "drive " .. name .. " has no disk inserted"
      elseif not disk.hasData(name) then
        issues[#issues + 1] = "the disc in drive " .. name .. " is not a floppy disk"
      else
        local mount = disk.getMountPath(name)
        if mount then
          drives[#drives + 1] = {
            name = name,
            mount = mount,
            id = disk.getID(name),
            label = disk.getLabel(name)
          }
        else
          issues[#issues + 1] = "the disk in drive " .. name .. " cannot be mounted"
        end
      end
    end
  end
  return drives, issues
end

-- Picks the drive to use. Returns drive | nil, code, message
function Floppy.select(drives, issues, preferred)
  if preferred then
    for _, drive in ipairs(drives) do
      if drive.name == preferred then return drive end
    end
    return nil, "drive_not_found",
      "No usable floppy disk in drive '" .. tostring(preferred) .. "'."
  end
  if #drives == 1 then return drives[1] end
  if #drives == 0 then
    if #issues > 0 then
      return nil, "no_disk", "No floppy disk available: " .. table.concat(issues, "; ") .. "."
    end
    return nil, "no_drive",
      "No disk drive found. Attach a disk drive and insert a floppy disk."
  end
  local names = {}
  for _, drive in ipairs(drives) do names[#names + 1] = drive.name end
  return nil, "ambiguous_drive",
    "Several floppy disks are inserted (" .. table.concat(names, ", ")
      .. "). Choose one with --drive <name>."
end

-- Writes `content` to <mount>/<filename> after checking space and read-only
-- state, then reads it back. Returns { path, bytes } | nil, code, message
function Floppy.write(drive, filename, content, options)
  options = options or {}
  local mount = drive.mount
  if fs.isReadOnly(mount) then
    return nil, "disk_read_only", "The floppy disk is read-only."
  end

  local target = fs.combine(mount, filename)
  local existingSize = 0
  if fs.exists(target) then
    if fs.isDir(target) then
      return nil, "target_is_directory", filename .. " exists on the disk as a directory."
    end
    if not options.overwrite then
      return nil, "file_exists", "The floppy disk already contains " .. filename .. "."
    end
    existingSize = fs.getSize(target)
  end

  local okFree, free = pcall(fs.getFreeSpace, mount)
  if not okFree or type(free) ~= "number" then
    return nil, "space_unknown", "Cannot determine free space on the floppy disk."
  end
  local needed = #content + Floppy.SPACE_MARGIN
  if free + existingSize < needed then
    return nil, "not_enough_space", string.format(
      "Not enough free space on the floppy disk: %d bytes needed, %d available.",
      needed, free + existingSize)
  end

  local ok, err = pcall(function()
    local handle = fs.open(target, "w")
    if not handle then error("cannot open file for writing", 0) end
    local writeOk, writeErr = pcall(handle.write, content)
    local closeOk, closeErr = pcall(handle.close)
    if not writeOk then error(tostring(writeErr), 0) end
    if not closeOk then error(tostring(closeErr), 0) end
  end)
  if not ok then
    pcall(fs.delete, target)
    return nil, "write_failed", "Writing to the floppy disk failed: " .. tostring(err)
  end

  local handle = fs.open(target, "r")
  local back = handle and handle.readAll()
  if handle then handle.close() end
  if back ~= content then
    pcall(fs.delete, target)
    return nil, "verify_failed", "The file read back from the floppy disk does not match."
  end
  return { path = target, bytes = #content }
end

return Floppy
