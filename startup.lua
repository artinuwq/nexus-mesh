-- Nexus bootstrap entry point. Keep this file small and independently recoverable.
local corePath = "/nexus/core/main.lua"
if fs.exists(corePath) then
  shell.run("lua", corePath)
else
  print("Nexus Core is not installed.")
  print("Run the installation instructions in README.md.")
end
