-- Interactive peripheral browser, used by `nexus peripherals`.
-- Lists attached peripherals, shows the actions (methods) of the chosen one and
-- can call them. Works with any peripheral, including modded ones.
local M = {}

local unpack = table.unpack or unpack

-- Friendly names for common types. Anything not listed is shown with its raw type.
local FRIENDLY = {
  monitor = "Monitor",
  modem = "Modem",
  speaker = "Speaker",
  printer = "Printer",
  drive = "Disk drive",
  computer = "Computer",
  turtle = "Turtle",
  redstone_relay = "Redstone relay",
  fissionReactorLogicAdapter = "Mekanism fission reactor",
  fusionReactorLogicAdapter = "Mekanism fusion reactor",
  turbineValve = "Mekanism turbine",
  boilerValve = "Mekanism boiler",
  inductionPort = "Mekanism induction matrix"
}

-- Methods that only read state run without a confirmation.
local READ_ONLY = { "^get", "^is[A-Z]", "^has", "^can", "^list", "^size" }

local function isReadOnly(method)
  for _, pattern in ipairs(READ_ONLY) do
    if method:match(pattern) then return true end
  end
  return false
end

local function scan()
  local items = {}
  for _, name in ipairs(peripheral.getNames()) do
    local kind = peripheral.getType(name)
    if kind then
      items[#items + 1] = { name = name, type = kind, label = FRIENDLY[kind] or kind }
    end
  end
  return items
end

local function ask(prompt)
  write(prompt)
  return (read() or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function parseValue(word)
  if word == "true" then return true end
  if word == "false" then return false end
  return tonumber(word) or word
end

local function show(value)
  if type(value) == "table" then
    return (textutils.serialize or textutils.serializeJSON)(value)
  end
  return tostring(value)
end

local function output(text)
  if textutils.pagedPrint then textutils.pagedPrint(text) else print(text) end
end

local function callMethod(item, method)
  if not isReadOnly(method) then
    local answer = ask(method .. " may change the device. Run it? (y/N) "):lower()
    if answer ~= "y" and answer ~= "yes" then
      print("Cancelled.")
      return
    end
  end
  local line = ask("Arguments (space separated, empty for none): ")
  local args = {}
  for word in line:gmatch("%S+") do args[#args + 1] = parseValue(word) end
  local result = { pcall(peripheral.call, item.name, method, unpack(args, 1, #args)) }
  if not result[1] then
    printError("Error: " .. tostring(result[2]))
    return
  end
  if #result == 1 then
    print("OK (no result)")
    return
  end
  local lines = {}
  for i = 2, #result do lines[#lines + 1] = show(result[i]) end
  output(table.concat(lines, "\n"))
end

local function deviceMenu(item)
  while true do
    local methods = peripheral.getMethods(item.name) or {}
    table.sort(methods)
    print("")
    print(item.label .. " [" .. item.name .. "] - actions:")
    if #methods == 0 then print("  (no actions)") end
    for index, method in ipairs(methods) do
      print(("%d) %s%s"):format(index, method, isReadOnly(method) and "" or "  (changes state)"))
    end
    print("0) back")
    local answer = ask("> ")
    if answer == "0" or answer == "back" then return end
    local choice = tonumber(answer)
    if choice and methods[choice] then
      callMethod(item, methods[choice])
    else
      print("No such item.")
    end
  end
end

function M.run()
  while true do
    local items = scan()
    if #items == 0 then
      print("No peripherals attached.")
      return
    end
    print("Attached peripherals:")
    for index, item in ipairs(items) do
      print(("%d) %s  [%s]"):format(index, item.label, item.name))
    end
    print("0) exit")
    local answer = ask("> ")
    if answer == "0" or answer == "exit" then return end
    local choice = tonumber(answer)
    if choice and items[choice] then
      deviceMenu(items[choice])
    else
      print("No such item.")
    end
  end
end

return M
