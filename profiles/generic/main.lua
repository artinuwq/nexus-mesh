-- Профиль "generic". Этот файл запускается при старте компьютера,
-- если в /nexus/system/device.json стоит "profile": "generic".
-- Копируй папку profiles/generic как основу для своего профиля.
local common = dofile("/nexus/lib/common.lua")   -- общая библиотека

local device = common.device()
common.log("Профиль generic: " .. device.name .. " (" .. device.device_id .. ")")

-- ===== ТВОЙ КОД ЗДЕСЬ: выполняется один раз при запуске =====
common.log("Монитор: " .. (common.findPeripheral("monitor") and "есть" or "нет"))
common.log("Модем:   " .. (common.findPeripheral("modem") and "есть" or "нет"))

-- ===== СЕТЬ (необязательно) =====
local Network, why = common.network()
if not Network then
  common.log("Сети нет: " .. tostring(why))
  return
end

-- Что другим компьютерам разрешено у нас просить. По умолчанию всё запрещено.
Network.setAuthorizer(function(senderDeviceId, action)
  return action == "device.ping"
end)
Network.on("device.ping", function(payload)
  return { name = device.name, profile = device.profile, echo = payload }
end)

-- Бесконечный цикл программы: меняй паузу и действия под себя.
local function loop()
  while true do
    Network.discover()
    os.sleep(10)
    common.log("Соседей в сети: " .. #Network.getPeers())
  end
end

parallel.waitForAll(Network.run, loop)
