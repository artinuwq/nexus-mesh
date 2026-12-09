-- Профиль "reactor-control": ЗАГОТОВКА, реальной логики реактора здесь пока нет.
-- Файлы этой папки ставятся только на компьютеры с этим профилем.
-- Код, нужный всем профилям, держи в общей библиотеке /nexus/lib/.
local common = dofile("/nexus/lib/common.lua")
common.log("reactor-control запущен на " .. common.device().name)

local monitor = common.findPeripheral("monitor")

-- ===== ТВОЙ КОД ЗДЕСЬ =====
while true do
  -- TODO: прочитай датчики, прими решение, управляй редстоуном:
  --   common.setSignal("back", true)
  if monitor then
    monitor.clear(); monitor.setCursorPos(1, 1)
    monitor.write("reactor-control: работает")
  end
  os.sleep(1)
end
