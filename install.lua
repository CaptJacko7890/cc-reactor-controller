-- Installer: wget run https://raw.githubusercontent.com/CaptJacko7890/cc-reactor-controller/main/install.lua
local base = "https://raw.githubusercontent.com/CaptJacko7890/cc-reactor-controller/main/"

local function get(name, dest)
  local res, err = http.get(base .. name .. "?t=" .. os.epoch("utc"))
  if not res then error("Download failed for " .. name .. ": " .. tostring(err)) end
  local body = res.readAll()
  res.close()
  local f = fs.open(dest, "w")
  f.write(body)
  f.close()
  print("Saved " .. dest)
end

get("reactor.lua", "/reactor.lua")

local f = fs.open("/startup.lua", "w")
f.write('shell.run("reactor")\n')
f.close()
print("Saved /startup.lua (runs the controller on boot)")

print("Starting...")
sleep(1)
shell.run("reactor")
