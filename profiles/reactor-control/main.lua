-- Profile "reactor-control"
local common = dofile("/nexus/lib/common.lua")
common.log("reactor-control started on " .. common.device().name)

local monitor = common.findPeripheral("monitor")
local reactor = common.findPeripheral("fissionReactorLogicAdapter")
local matrix  = common.findPeripheral("inductionPort")
local relay   = common.findPeripheral("redstone_relay")

if not monitor or not reactor then
  common.log("ERROR: Monitor or Fission Reactor Logic Adapter not found!")
  error("Check peripheral connections")
end

if not matrix then
  common.log("WARNING: Induction Port (inductionPort) not found, energy auto-control disabled.")
end

if not relay then
  common.log("WARNING: Redstone Relay (redstone_relay) not found, SCRAM alarm signal disabled.")
else
  relay.setOutput("front", false) -- Ensure alarm is off at script startup
end

-- Safety limits (SCRAM) and energy thresholds
local LIMITS = {
  maxTemp = 1000,      -- Max core temperature in Kelvin (meltdown at 1200K)
  minCoolant = 0.50,   -- Min coolant level (50%)
  maxWaste = 0.85,     -- Max nuclear waste level (85%)
  maxHeated = 0.90,    -- Max heated coolant/steam buffer (90%)
  
  -- Induction Matrix thresholds
  matrixStop = 0.90,   -- Shut down reactor at >= 90% energy
  matrixStart = 0.50   -- Restart reactor when energy drops < 50%
}

local scramReason = nil
local energyStandby = false
local alarmLatch = false -- Latch for Redstone Relay SCRAM alarm

monitor.setTextScale(0.5)

-- Progress bar helper function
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

-- Main loop
while true do
  -- 1. Collect reactor telemetry
  local active = reactor.getStatus()
  local temp = reactor.getTemperature()
  local damage = reactor.getDamagePercent()
  local burnRate = reactor.getActualBurnRate()
  local maxBurn = reactor.getMaxBurnRate()
  
  local coolant = reactor.getCoolantFilledPercentage()
  local heated = reactor.getHeatedCoolantFilledPercentage()
  local fuel = reactor.getFuelFilledPercentage()
  local waste = reactor.getWasteFilledPercentage()

  -- Collect Induction Matrix telemetry
  local energyPct = nil
  if matrix then
    energyPct = matrix.getEnergyFilledPercentage()
  end

    -- 2. Emergency safety checks (SCRAM has top priority)
  local tripReason = nil
  if temp > LIMITS.maxTemp then
    tripReason = string.format("OVERHEAT (%d K)", math.floor(temp))
  elseif coolant < LIMITS.minCoolant then
    tripReason = string.format("LOW COOLANT (%d%%)", math.floor(coolant * 100))
  elseif waste > LIMITS.maxWaste then
    tripReason = string.format("WASTE FULL (%d%%)", math.floor(waste * 100))
  elseif heated > LIMITS.maxHeated then
    tripReason = string.format("OUTPUT FULL (%d%%)", math.floor(heated * 100))
  elseif damage > 0 then
    tripReason = string.format("CORE DAMAGE (%d%%)", math.floor(damage))
  end

  if tripReason then
    if active then
      -- Reactor was running and just tripped -> trigger SCRAM and latch relay ON
      pcall(reactor.scram)
      active = false
      scramReason = tripReason
      energyStandby = false
      alarmLatch = true
      common.log("SCRAM! Emergency shutdown: " .. tripReason)
    else
      -- Keep updating the current fault reason while offline
      scramReason = tripReason
    end
  elseif not active and temp < 400 and coolant > 0.8 and waste < 0.5 and damage == 0 then
    scramReason = nil
  end

  -- 3. Induction Matrix auto-control
  if matrix and not scramReason then
    if active and energyPct >= LIMITS.matrixStop then
      pcall(reactor.scram)
      active = false
      energyStandby = true
      common.log(string.format("STANDBY: Matrix at %d%%, reactor stopped.", math.floor(energyPct * 100)))
    elseif not active and energyStandby and energyPct < LIMITS.matrixStart then
      if fuel > 0.01 and coolant > 0.60 then
        pcall(reactor.activate)
        active = reactor.getStatus()
        energyStandby = false
        common.log(string.format("START: Matrix dropped to %d%%, reactor activated.", math.floor(energyPct * 100)))
      end
    end
  end

  -- 4. Redstone Relay SCRAM alarm control
  -- Turns ON when SCRAM occurs; turns OFF only when reactor is active again
  if active and alarmLatch then
    alarmLatch = false
    common.log("ALARM CLEARED: Reactor is active again.")
  end

  if relay then
    relay.setOutput("front", alarmLatch)
  end

  -- 5. Render UI
  local w, h = monitor.getSize()
  monitor.setBackgroundColor(colors.black)
  monitor.clear()

  -- Header
  monitor.setBackgroundColor(colors.blue)
  monitor.setCursorPos(1, 1)
  monitor.write(string.rep(" ", w))
  monitor.setCursorPos(2, 1)
  monitor.setTextColor(colors.white)
  monitor.write("NEXUS // " .. string.upper(common.device().name))
  monitor.setBackgroundColor(colors.black)

  -- Reactor status
  monitor.setCursorPos(2, 3)
  monitor.setTextColor(colors.lightGray)
  monitor.write("STATUS: ")
  if scramReason then
    monitor.setTextColor(colors.red)
    monitor.write("SCRAM [" .. scramReason .. "]")
  elseif active then
    monitor.setTextColor(colors.lime)
    monitor.write("ACTIVE (" .. burnRate .. " / " .. maxBurn .. " mB/t)")
  elseif energyStandby then
    monitor.setTextColor(colors.yellow)
    monitor.write("STANDBY (MATRIX FULL)")
  elseif alarmLatch then
    monitor.setTextColor(colors.red)
    monitor.write("OFFLINE (SCRAM LATCHED)")
  else
    monitor.setTextColor(colors.orange)
    monitor.write("OFFLINE (MANUAL)")
  end

  -- Reactor metrics
  local tempColor = temp > 850 and colors.red or (temp > 600 and colors.orange or colors.lime)
  drawBar(5, "CORE TEMPERATURE", (temp - 300) / 900, tempColor, math.floor(temp) .. " K / 1200 K")

  local coolColor = coolant < 0.6 and colors.red or colors.cyan
  drawBar(8, "COOLANT (WATER / SODIUM)", coolant, coolColor, math.floor(coolant * 100) .. "%")

  local fuelColor = fuel < 0.2 and colors.orange or colors.green
  drawBar(11, "FISSILE FUEL", fuel, fuelColor, math.floor(fuel * 100) .. "%")

  local wasteColor = waste > 0.75 and colors.red or colors.purple
  drawBar(14, "NUCLEAR WASTE", waste, wasteColor, math.floor(waste * 100) .. "%")

  local heatColor = heated > 0.8 and colors.red or colors.lightBlue
  drawBar(17, "HEATED OUTPUT (STEAM / NA)", heated, heatColor, math.floor(heated * 100) .. "%")

  -- Induction Matrix metric
  if energyPct then
    local matColor = energyPct >= LIMITS.matrixStop and colors.yellow or (energyPct < LIMITS.matrixStart and colors.orange or colors.lime)
    drawBar(20, "INDUCTION MATRIX", energyPct, matColor, math.floor(energyPct * 100) .. "%")
  end

  -- Damage warning
  if damage > 0 then
    monitor.setCursorPos(2, 23)
    monitor.setBackgroundColor(colors.red)
    monitor.setTextColor(colors.white)
    monitor.write(" WARNING! CORE DAMAGE: " .. math.floor(damage) .. "% ")
    monitor.setBackgroundColor(colors.black)
  end

  os.sleep(0.5)
end
