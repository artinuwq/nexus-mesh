-- Профиль "reactor-control"
local common = dofile("/nexus/lib/common.lua")
common.log("reactor-control запущен на " .. common.device().name)

local monitor = common.findPeripheral("monitor")
local reactor = common.findPeripheral("fissionReactorLogicAdapter")
local matrix  = common.findPeripheral("inductionPort") -- В Mekanism блок называется inductionPort

if not monitor or not reactor then
  common.log("ОШИБКА: Монитор или адаптер реактора не найдены!")
  error("Проверь подключение периферии")
end

if not matrix then
  common.log("ПРЕДУПРЕЖДЕНИЕ: Индукционный порт (inductionPort) не найден, авто-режим по энергии отключён.")
end

-- Настройки безопасности (SCRAM) и управления энергией
local LIMITS = {
  maxTemp = 1000,      -- Макс. температура в Кельвинах (взрыв на 1200K)
  minCoolant = 0.50,   -- Мин. уровень охладителя (50%)
  maxWaste = 0.85,     -- Макс. уровень отходов (85%)
  maxHeated = 0.90,    -- Макс. заполнение буфера пара/натрия (90%)
  
  -- Пороги для индукционной матрицы
  matrixStop = 0.90,   -- Выключаем реактор при 90% заряда
  matrixStart = 0.50   -- Включаем обратно, когда заряд упал ниже 50%
}

local scramReason = nil
local energyStandby = false -- Флаг штатной паузы по заполнению матрицы

monitor.setTextScale(0.5)

-- Функция отрисовки прогресс-бара
local function drawBar(y, label, percent, color, valueText)
  local w, _ = monitor.getSize()
  monitor.setCursorPos(2, y)
  monitor.setTextColor(colors.lightGray)
  monitor.write(label)
  
  monitor.setCursorPos(w - #valueText, y)
  monitor.setTextColor(colors.white)
  monitor.write(valueText)

  local barWidth = w - 2
  local filled = math.floor(barWidth * math.max(0, math.min(1, percent)))
  
  monitor.setCursorPos(2, y + 1)
  monitor.setBackgroundColor(color)
  monitor.write(string.rep(" ", filled))
  
  monitor.setBackgroundColor(colors.gray)
  monitor.write(string.rep(" ", barWidth - filled))
  monitor.setBackgroundColor(colors.black)
end

-- Основной цикл
while true do
  -- 1. Сбор телеметрии реактора
  local active = reactor.getStatus()
  local temp = reactor.getTemperature()
  local damage = reactor.getDamagePercent()
  local burnRate = reactor.getActualBurnRate()
  local maxBurn = reactor.getMaxBurnRate()
  
  local coolant = reactor.getCoolantFilledPercentage()
  local heated = reactor.getHeatedCoolantFilledPercentage()
  local fuel = reactor.getFuelFilledPercentage()
  local waste = reactor.getWasteFilledPercentage()

  -- Сбор телеметрии индукционной матрицы (если подключена)
  local energyPct = nil
  if matrix then
    energyPct = matrix.getEnergyFilledPercentage()
  end

  -- 2. Проверка аварийных условий (SCRAM имеет наивысший приоритет!)
  local tripReason = nil
  if temp > LIMITS.maxTemp then
    tripReason = string.format("ПЕРЕГРЕВ (%d K)", math.floor(temp))
  elseif coolant < LIMITS.minCoolant then
    tripReason = string.format("МАЛО ОХЛАДИТЕЛЯ (%d%%)", math.floor(coolant * 100))
  elseif waste > LIMITS.maxWaste then
    tripReason = string.format("ПЕРЕПОЛНЕНИЕ ОТХОДОВ (%d%%)", math.floor(waste * 100))
  elseif heated > LIMITS.maxHeated then
    tripReason = string.format("ЗАБИТ ВЫХОД ПАРА (%d%%)", math.floor(heated * 100))
  elseif damage > 0 then
    tripReason = string.format("ПОВРЕЖДЕНИЕ КОРПУСА (%d%%)", math.floor(damage))
  end

  if tripReason then
    if active then
      pcall(reactor.scram)
      active = false
    end
    if scramReason ~= tripReason then
      scramReason = tripReason
      energyStandby = false -- Авария сбрасывает режим ожидания энергии
      common.log("SCRAM! Аварийная остановка: " .. tripReason)
    end
  elseif scramReason and temp < 400 and coolant > 0.8 and waste < 0.5 and damage == 0 then
    -- Сбрасываем надпись тревоги, когда всё остыло (но оставляем реактор выключенным)
    scramReason = nil
  end

  -- 3. Автоматика по уровню заряда индукционной матрицы (работает только если НЕТ аварии)
  if matrix and not scramReason then
    if active and energyPct >= LIMITS.matrixStop then
      -- Заряд >= 90%: штатно останавливаем реактор
      pcall(reactor.scram)
      active = false
      energyStandby = true
      common.log(string.format("STANDBY: Матрица заряжена на %d%%, реактор остановлен.", math.floor(energyPct * 100)))
    elseif not active and energyStandby and energyPct < LIMITS.matrixStart then
      -- Заряд упал < 50%, а реактор был остановлен именно по энергии: запускаем!
      -- Дополнительная проверка, что есть топливо и вода перед стартом
      if fuel > 0.01 and coolant > 0.60 then
        pcall(reactor.activate)
        active = reactor.getStatus()
        energyStandby = false
        common.log(string.format("START: Заряд матрицы упал до %d%%, реактор запущен.", math.floor(energyPct * 100)))
      end
    end
  end

  -- 4. Отрисовка интерфейса
  local w, h = monitor.getSize()
  monitor.setBackgroundColor(colors.black)
  monitor.clear()

  -- Шапка
  monitor.setBackgroundColor(colors.blue)
  monitor.setCursorPos(1, 1)
  monitor.write(string.rep(" ", w))
  monitor.setCursorPos(2, 1)
  monitor.setTextColor(colors.white)
  monitor.write("NEXUS // " .. string.upper(common.device().name))
  monitor.setBackgroundColor(colors.black)

  -- Статус реактора
  monitor.setCursorPos(2, 3)
  monitor.setTextColor(colors.lightGray)
  monitor.write("СТАТУС: ")
  if scramReason then
    monitor.setTextColor(colors.red)
    monitor.write("SCRAM [" .. scramReason .. "]")
  elseif active then
    monitor.setTextColor(colors.lime)
    monitor.write("АКТИВЕН (" .. burnRate .. " / " .. maxBurn .. " mB/t)")
  elseif energyStandby then
    monitor.setTextColor(colors.yellow)
    monitor.write("ПАУЗА (МАТРИЦА ЗАРЯЖЕНА)")
  else
    monitor.setTextColor(colors.orange)
    monitor.write("ОСТАНОВЛЕН ВРУЧНУЮ")
  end

  -- Показатели реактора
  local tempColor = temp > 850 and colors.red or (temp > 600 and colors.orange or colors.lime)
  drawBar(5, "ТЕМПЕРАТУРА ЯДРА", (temp - 300) / 900, tempColor, math.floor(temp) .. " K / 1200 K")

  local coolColor = coolant < 0.6 and colors.red or colors.cyan
  drawBar(8, "ОХЛАДИТЕЛЬ (ВОДА/НАТРИЙ)", coolant, coolColor, math.floor(coolant * 100) .. "%")

  local fuelColor = fuel < 0.2 and colors.orange or colors.green
  drawBar(11, "ТОПЛИВО (FISSILE FUEL)", fuel, fuelColor, math.floor(fuel * 100) .. "%")

  local wasteColor = waste > 0.75 and colors.red or colors.purple
  drawBar(14, "ОТХОДЫ (NUCLEAR WASTE)", waste, wasteColor, math.floor(waste * 100) .. "%")

  local heatColor = heated > 0.8 and colors.red or colors.lightBlue
  drawBar(17, "ВЫХОД (ПАР / ГОР. НАТРИЙ)", heated, heatColor, math.floor(heated * 100) .. "%")

  -- Показатель индукционной матрицы
  if energyPct then
    local matColor = energyPct >= LIMITS.matrixStop and colors.yellow or (energyPct < LIMITS.matrixStart and colors.orange or colors.lime)
    drawBar(20, "ИНДУКЦИОННАЯ МАТРИЦА", energyPct, matColor, math.floor(energyPct * 100) .. "%")
  end

  -- Повреждения (если есть)
  if damage > 0 then
    monitor.setCursorPos(2, 23)
    monitor.setBackgroundColor(colors.red)
    monitor.setTextColor(colors.white)
    monitor.write(" ВНИМАНИЕ! УРОН КОРПУСУ: " .. math.floor(damage) .. "% ")
    monitor.setBackgroundColor(colors.black)
  end

  os.sleep(0.5)
end
