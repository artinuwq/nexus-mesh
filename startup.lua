-- Nexus bootstrap entry point. Keep this file small and independently recoverable.
-- Make the `nexus` command (nexus/bin/nexus.lua) available in the shell.
if shell and shell.path and shell.setPath then
  local binDir = "/nexus/bin"
  local current = shell.path()
  if not (":" .. current .. ":"):find(":" .. binDir .. ":", 1, true) then
    shell.setPath(current .. ":" .. binDir)
  end
end

local corePath = "/nexus/core/main.lua"
if fs.exists(corePath) then
  shell.run("lua", corePath)
else
  print("Nexus Core is not installed.")
  print("Run the installation instructions in README.md.")
end
