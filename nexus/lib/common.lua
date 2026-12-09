-- Общая библиотека Nexus. Ставится на КАЖДЫЙ компьютер, независимо от профиля.
-- Подключение из любого кода:
--   local common = dofile("/nexus/lib/common.lua")
-- Новые общие библиотеки клади рядом: /nexus/lib/<имя>.lua, подключай через common.use("<имя>").
local M = {}

-- Печатает строку со временем: [12:30] текст
function M.log(text)
  print("[" .. textutils.formatTime(os.time(), true) .. "] " .. tostring(text))
end

-- Читает JSON-файл. Возвращает таблицу, либо nil и текст ошибки.
function M.readJson(path)
  if not fs.exists(path) then return nil, "нет файла " .. path end
  local h = fs.open(path, "r")
  local data = textutils.unserializeJSON(h.readAll())
  h.close()
  if type(data) ~= "table" then return nil, "неверный JSON в " .. path end
  return data
end

-- Данные этого компьютера: { device_id, name, profile }.
function M.device()
  return M.readJson("/nexus/system/device.json") or { device_id = "?", name = "?", profile = "generic" }
end

-- Подключает другую общую библиотеку: local x = common.use("x")  -> /nexus/lib/x.lua
local cache = {}
function M.use(name)
  if not cache[name] then cache[name] = dofile("/nexus/lib/" .. name .. ".lua") end
  return cache[name]
end

-- Находит подключённое устройство по типу: "monitor", "modem", ...
function M.findPeripheral(kind)
  return peripheral.find(kind)
end

-- Запускает сетевой сервис Nexus. Возвращает объект Network или nil и причину.
-- Дальше вызывающий код сам делает parallel.waitForAll(Network.run, ваша_функция).
function M.network()
  if not fs.exists("/nexus/system/network.key") then
    return nil, "компьютер не в сети (выполни `nexus join`)"
  end
  local Network = dofile("/nexus/network/network.lua")
  local ok, err = Network.init(M.device())
  if not ok then return nil, tostring(err) end
  ok, err = Network.open()
  if not ok then return nil, tostring(err) end
  return Network
end

-- Процент: M.percent(50, 200) -> 25
function M.percent(value, max)
  if max == 0 then return 0 end
  return math.floor(value / max * 100 + 0.5)
end

-- Редстоун: side = "top", "bottom", "left", "right", "front", "back"
function M.setSignal(side, on)
  redstone.setOutput(side, on and true or false)
end

-- ===== ДОБАВЛЯЙ СВОИ ОБЩИЕ ФУНКЦИИ НИЖЕ =====

return M
