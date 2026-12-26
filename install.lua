-- Installer: wget run https://raw.githubusercontent.com/CaptJacko7890/cc-reactor-controller/main/install.lua
local repo = "CaptJacko7890/cc-reactor-controller"
local ref = "main"
-- ask GitHub for the newest commit so we skip its few-minute file cache
local api = http.get("https://api.github.com/repos/" .. repo .. "/commits/main", { ["User-Agent"] = "cc-reactor-installer" })
if api then
  local sha = api.readAll():match('"sha"%s*:%s*"(%x+)"')
  api.close()
  if sha then ref = sha end
end
local base = "https://raw.githubusercontent.com/" .. repo .. "/" .. ref .. "/"
print("Installing version " .. ref:sub(1, 7))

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
