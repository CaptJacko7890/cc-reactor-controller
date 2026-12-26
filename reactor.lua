-- Reactor Controller for Extreme Reactors 2 (passive cooled) on CC:Tweaked
-- Built for a 2x3 (36 x 38) or 2x4 (36 x 52) advanced monitor at text scale 0.5.
-- Settings are saved in /reactor.cfg

local VERSION = "1.7"
local CFG_FILE = "/reactor.cfg"

---------------------------------------------------------------- config
local cfg = {
  bufMin = 30,          -- AUTO: rods fully out at or below this buffer %
  bufMax = 70,          -- AUTO: rods fully in at or above this buffer %
  auto = true,
  scramTemp = 1800,     -- casing C: rods go 100% in above this
  ejectWaste = 1000,    -- mB of waste before auto-eject (0 = off)
  coreSize = "",        -- e.g. "7x7x9" - the mod can't report the size
  textScale = 0.5,
  monitor = nil,        -- peripheral name, nil = first monitor found
  reactor = nil,        -- peripheral name, nil = first reactor found
  maxRodStep = 5,       -- most the rods move per update in AUTO (%)
}

local function loadCfg()
  if fs.exists(CFG_FILE) then
    local f = fs.open(CFG_FILE, "r")
    local t = textutils.unserialize(f.readAll())
    f.close()
    if type(t) == "table" then for k, v in pairs(t) do cfg[k] = v end end
  end
end

local function saveCfg()
  local f = fs.open(CFG_FILE, "w")
  f.write(textutils.serialize(cfg))
  f.close()
end

---------------------------------------------------------------- helpers
local function clamp(v, a, b) if v < a then return a elseif v > b then return b end return v end
local function round(v) return math.floor(v + 0.5) end

local function fmt(n)
  local a = math.abs(n)
  local s
  if a >= 1e9 then s = string.format("%.1fG", n / 1e9)
  elseif a >= 1e6 then s = string.format("%.1fM", n / 1e6)
  elseif a >= 1e3 then s = string.format("%.1fk", n / 1e3)
  else s = string.format("%d", round(n)) end
  return s
end

local function fmtTime(sec)
  if sec < 60 then return round(sec) .. " s" end
  if sec < 3600 then return round(sec / 60) .. " min" end
  return string.format("%.1f h", sec / 3600)
end

---------------------------------------------------------------- peripherals
local reactor, mon

local function findPeripherals()
  reactor = cfg.reactor and peripheral.wrap(cfg.reactor) or peripheral.find("BigReactors-Reactor")
  mon = cfg.monitor and peripheral.wrap(cfg.monitor) or peripheral.find("monitor")
  if mon then mon.setTextScale(cfg.textScale) end
end

local function rcall(name, ...)
  if not reactor then return nil end
  local ok, a = pcall(reactor[name], ...)
  if ok then return a end
  return nil
end

---------------------------------------------------------------- state
local S = {
  tab = "main", range = "1m",
  on = false, buf = 0, stored = 0, cap = 1, gen = 0, drain = 0,
  rod = 0, rods = {}, rodCount = 0,
  caseT = 0, fuelT = 0, fuel = 0, fuelMax = 1, waste = 0, fuelUse = 0,
  scram = false, lastStored = nil, lastTime = nil, drainAvg = {},
  ok = false, assembled = true,
}

local RANGES = {
  { id = "1m",  interval = 1 },
  { id = "10m", interval = 10 },
  { id = "1h",  interval = 60 },
}
local HIST_LEN = 60
local hist = {}
for _, r in ipairs(RANGES) do
  hist[r.id] = { interval = r.interval, samples = {}, acc = { buf = 0, gen = 0, drain = 0, rod = 0, n = 0 }, last = os.clock() }
end

local function pushHistory()
  local now = os.clock()
  for _, r in ipairs(RANGES) do
    local h = hist[r.id]
    local a = h.acc
    a.buf, a.gen, a.drain, a.rod, a.n = a.buf + S.buf, a.gen + S.gen, a.drain + S.drain, a.rod + S.rod, a.n + 1
    if now - h.last >= h.interval then
      table.insert(h.samples, { buf = a.buf / a.n, gen = a.gen / a.n, drain = a.drain / a.n, rod = a.rod / a.n })
      if #h.samples > HIST_LEN then table.remove(h.samples, 1) end
      h.acc = { buf = 0, gen = 0, drain = 0, rod = 0, n = 0 }
      h.last = now
    end
  end
end

---------------------------------------------------------------- reading + control
local function readReactor()
  if not reactor then S.ok = false return end
  local assembled = rcall("isMachineAssembled")
  if assembled == false then S.ok = false S.assembled = false return end
  S.assembled = true
  local e = rcall("getEnergyStats")
  local f = rcall("getFuelStats")
  if not e or not f then S.ok = false return end
  S.ok = true
  S.on = rcall("getActive") and true or false
  S.stored = e.energyStored or 0
  S.cap = math.max(1, e.energyCapacity or 1)
  S.gen = e.energyProducedLastTick or 0
  S.buf = S.stored / S.cap * 100
  S.fuel = f.fuelAmount or 0
  S.fuelMax = math.max(1, f.fuelCapacity or 1)
  S.fuelT = f.fuelTemperature or 0
  S.fuelUse = f.fuelConsumedLastTick or 0
  S.waste = f.wasteAmount or 0
  S.caseT = rcall("getCasingTemperature") or 0
  local levels = rcall("getControlRodsLevels")
  S.rods = {}
  local sum, n = 0, 0
  if type(levels) == "table" then
    for i = 0, 255 do
      local v = levels[i]
      if v == nil then if i > 0 then break end else table.insert(S.rods, v) sum = sum + v n = n + 1 end
    end
  end
  if n == 0 then
    local count = rcall("getNumberOfControlRods") or 0
    for i = 0, count - 1 do
      local v = rcall("getControlRodLevel", i)
      if v then table.insert(S.rods, v) sum = sum + v n = n + 1 end
    end
  end
  S.rodCount = n
  S.rod = n > 0 and sum / n or 0

  -- drain = generation minus what went into the buffer, averaged over 2 s
  local now = os.epoch("utc")
  if S.lastStored and S.lastTime and now > S.lastTime then
    local ticks = (now - S.lastTime) / 50
    local d = S.gen - (S.stored - S.lastStored) / ticks
    table.insert(S.drainAvg, math.max(0, d))
    if #S.drainAvg > 4 then table.remove(S.drainAvg, 1) end
    local t = 0
    for _, v in ipairs(S.drainAvg) do t = t + v end
    S.drain = t / #S.drainAvg
  end
  S.lastStored, S.lastTime = S.stored, now
end

local function setRods(level)
  level = clamp(round(level), 0, 100)
  rcall("setAllControlRodLevels", level)
  S.rod = level
end

local function control()
  if not S.ok then return end
  -- safety: casing too hot -> rods fully in until it cools 10%
  if S.caseT > cfg.scramTemp then S.scram = true
  elseif S.scram and S.caseT < cfg.scramTemp * 0.9 then S.scram = false end
  if S.scram then setRods(100) return end

  -- waste
  if cfg.ejectWaste > 0 and S.waste >= cfg.ejectWaste then rcall("doEjectWaste") end

  -- AUTO: rods follow the buffer's position inside the min-max band
  if cfg.auto then
    local span = math.max(1, cfg.bufMax - cfg.bufMin)
    local target = clamp((S.buf - cfg.bufMin) / span * 100, 0, 100)
    local step = clamp(target - S.rod, -cfg.maxRodStep, cfg.maxRodStep)
    if math.abs(target - S.rod) >= 0.5 then setRods(S.rod + step) end
  end
end

---------------------------------------------------------------- drawing
local win            -- off-screen buffer on the monitor
local W, H = 36, 38
local TALL = false   -- true on a 2x4 monitor (52 rows): one-page layout
local buttons = {}

local function hex(c) return colors.toBlit(c) end

local function text(x, y, s, fg, bg)
  win.setCursorPos(x, y)
  win.setTextColor(fg or colors.white)
  win.setBackgroundColor(bg or colors.black)
  win.write(s)
end

local function fill(x1, y1, x2, y2, bg)
  win.setBackgroundColor(bg)
  local line = string.rep(" ", x2 - x1 + 1)
  for y = y1, y2 do win.setCursorPos(x1, y) win.write(line) end
end

local function rtext(x2, y, s, fg, bg) text(x2 - #s + 1, y, s, fg, bg) end

local function button(x1, y1, x2, y2, label, fg, bg, fn)
  fill(x1, y1, x2, y2, bg)
  local ly = y1 + math.floor((y2 - y1) / 2)
  text(x1 + math.floor((x2 - x1 + 1 - #label) / 2), ly, label, fg, bg)
  table.insert(buttons, { x1 = x1, y1 = y1, x2 = x2, y2 = y2, fn = fn })
end

-- Canvas: 2x3 sub-pixels per character using CC's teletext characters
local BITS = { 1, 2, 4, 8, 16 }
local Canvas = {}
Canvas.__index = Canvas
function Canvas.new(cw, ch, bg)
  local c = setmetatable({ cw = cw, ch = ch, pw = cw * 2, ph = ch * 3, p = {} }, Canvas)
  for y = 1, c.ph do
    local row = {}
    for x = 1, c.pw do row[x] = bg end
    c.p[y] = row
  end
  return c
end
function Canvas:set(x, y, col)
  if x >= 1 and y >= 1 and x <= self.pw and y <= self.ph then self.p[y][x] = col end
end
function Canvas:rect(x1, y1, x2, y2, col)
  for y = math.max(1, y1), math.min(self.ph, y2) do
    for x = math.max(1, x1), math.min(self.pw, x2) do self.p[y][x] = col end
  end
end
function Canvas:draw(ox, oy)
  for cy = 1, self.ch do
    local t, f, b = {}, {}, {}
    for cx = 1, self.cw do
      local x0, y0 = cx * 2 - 1, cy * 3 - 2
      local px = {
        self.p[y0][x0], self.p[y0][x0 + 1],
        self.p[y0 + 1][x0], self.p[y0 + 1][x0 + 1],
        self.p[y0 + 2][x0], self.p[y0 + 2][x0 + 1],
      }
      local bgc, fgc, code = px[6], nil, 0
      for i = 1, 5 do
        if px[i] ~= bgc then
          fgc = fgc or px[i]
          code = code + BITS[i]
        end
      end
      if code == 0 then
        t[cx], f[cx], b[cx] = " ", hex(bgc), hex(bgc)
      else
        t[cx], f[cx], b[cx] = string.char(128 + code), hex(fgc), hex(bgc)
      end
    end
    win.setCursorPos(ox, oy + cy - 1)
    win.blit(table.concat(t), table.concat(f), table.concat(b))
  end
end

local function bufColor(v)
  if v < cfg.bufMin then return colors.blue elseif v > cfg.bufMax then return colors.orange end
  return colors.lime
end

-- 5x7 pixel font for the big buffer number
local FONT = {
  ["0"] = { "01110", "10001", "10011", "10101", "11001", "10001", "01110" },
  ["1"] = { "00100", "01100", "00100", "00100", "00100", "00100", "01110" },
  ["2"] = { "01110", "10001", "00001", "00010", "00100", "01000", "11111" },
  ["3"] = { "11110", "00001", "00001", "01110", "00001", "00001", "11110" },
  ["4"] = { "00010", "00110", "01010", "10010", "11111", "00010", "00010" },
  ["5"] = { "11111", "10000", "11110", "00001", "00001", "10001", "01110" },
  ["6"] = { "00110", "01000", "10000", "11110", "10001", "10001", "01110" },
  ["7"] = { "11111", "00001", "00010", "00100", "01000", "01000", "01000" },
  ["8"] = { "01110", "10001", "10001", "01110", "10001", "10001", "01110" },
  ["9"] = { "01110", "10001", "10001", "01111", "00001", "00010", "01100" },
  ["%"] = { "11001", "11010", "00010", "00100", "01000", "01011", "10011" },
}

local function drawBigNumber(x, y, str, col)
  local c = Canvas.new(23, 5, colors.black)
  local px = 1
  for i = 1, #str do
    local g = FONT[str:sub(i, i)]
    if g then
      for gy = 1, 7 do
        for gx = 1, 5 do
          if g[gy]:sub(gx, gx) == "1" then
            c:rect(px + (gx - 1) * 2, 1 + (gy - 1) * 2, px + (gx - 1) * 2 + 1, (gy - 1) * 2 + 2, col)
          end
        end
      end
    end
    px = px + 12
  end
  c:draw(x, y)
end

local function vbar(x, y, cw, ch, pct, col, fromTop, bg)
  local c = Canvas.new(cw, ch, bg or colors.gray)
  local n = round(clamp(pct, 0, 100) / 100 * c.ph)
  if fromTop then c:rect(1, 1, c.pw, n, col) else c:rect(1, c.ph - n + 1, c.pw, c.ph, col) end
  return c
end

-- bar graph of history samples; key picks the value, colFn picks colour
local function graph(c, samples, key, maxV, colFn, x0)
  x0 = x0 or 1
  local w = c.pw - x0 + 1
  local n = #samples
  if n == 0 then return end
  for x = 1, w do
    local i = math.floor((x - 1) * math.min(n, HIST_LEN) / w) + 1 + math.max(0, n - HIST_LEN)
    local s = samples[math.min(i, n)]
    local v = s[key]
    local hgt = round(clamp(v / maxV, 0, 1) * c.ph)
    c:rect(x0 + x - 1, c.ph - hgt + 1, x0 + x - 1, c.ph, colFn(v, s))
  end
end

local function drawHeader()
  fill(1, 1, W, 1, colors.blue)
  text(2, 1, "REACTOR 1  passive", colors.white, colors.blue)
  local st, col
  if not S.ok then st, col = "NO REACTOR", colors.red
  elseif S.scram then st, col = "SCRAM", colors.red
  elseif not S.on then st, col = "OFF", colors.red
  else st, col = cfg.auto and "AUTO" or "MANUAL", colors.lime end
  rtext(W - 1, 1, st, col, colors.blue)
  local tabs = { { "main", "MAIN" }, { "graph", "GRAPHS" }, { "set", "SETTINGS" } }
  if TALL then tabs = { { "main", "MAIN" }, { "set", "SETTINGS" } } end
  local tw = math.floor(W / #tabs)
  for i, t in ipairs(tabs) do
    local x1 = (i - 1) * tw + 1
    local x2 = (i == #tabs) and W or (i * tw)
    local sel = S.tab == t[1]
    button(x1, 2, x2, 2, t[2], sel and colors.black or colors.white, sel and colors.white or colors.gray,
      function() S.tab = t[1] end)
  end
end

-- frame: grey axis on the left and bottom, dotted grid lines at the given %s
local function frame(cv, grid)
  for _, p in ipairs(grid) do
    local y = cv.ph - round(p / 100 * cv.ph) + 1
    for x = 2, cv.pw, 4 do if cv.p[y] and cv.p[y][x] == colors.black then cv:set(x, y, colors.gray) end end
  end
  cv:rect(1, 1, 1, cv.ph, colors.gray)
  for x = 2, cv.pw do if cv.p[cv.ph][x] == colors.black then cv:set(x, cv.ph, colors.gray) end end
end

local function bufGraphColor(v) return bufColor(v) == colors.lime and colors.green or bufColor(v) end

local function rangeButtons(y)
  local bx = W - 1
  for i = #RANGES, 1, -1 do
    local r = RANGES[i]
    local lbl = " " .. r.id .. " "
    local sel = S.range == r.id
    button(bx - #lbl + 1, y, bx, y, lbl, sel and colors.black or colors.white, sel and colors.white or colors.gray,
      function() S.range = r.id end)
    bx = bx - #lbl - 1
  end
end

-- generation bars with the drain drawn as an orange line
local function genGraph(rows, samples)
  local maxV = 1
  for _, s in ipairs(samples) do maxV = math.max(maxV, s.gen, s.drain) end
  maxV = maxV * 1.1
  local g = Canvas.new(W - 5, rows, colors.black)
  graph(g, samples, "gen", maxV, function() return colors.green end, 2)
  local n = #samples
  if n > 0 then
    local w = g.pw - 1
    for x = 1, w do
      local s = samples[math.min(n, math.floor((x - 1) * n / w) + 1)]
      local y = g.ph - round(clamp(s.drain / maxV, 0, 1) * (g.ph - 1))
      g:set(x + 1, y, colors.orange)
    end
  end
  frame(g, { 50 })
  return g, maxV
end

-- buffer gauge, big number, rod bar and energy text, starting at row y
local function drawBufferBlock(y, gaugeRows, withSpark)
  local g = Canvas.new(6, gaugeRows, colors.gray)
  local n = round(clamp(S.buf, 0, 100) / 100 * g.ph)
  g:rect(1, g.ph - n + 1, g.pw, g.ph, bufColor(S.buf))
  local yMax = g.ph - round(cfg.bufMax / 100 * g.ph) + 1
  local yMin = g.ph - round(cfg.bufMin / 100 * g.ph) + 1
  g:rect(1, yMax, g.pw, yMax, colors.white)
  g:rect(1, yMin, g.pw, yMin, colors.white)
  g:draw(2, y)

  text(10, y, "BUFFER", colors.lightGray)
  drawBigNumber(10, y + 1, tostring(round(S.buf)) .. "%", bufColor(S.buf))
  vbar(34, y + 1, 2, 5, S.rod, colors.lightBlue, true):draw(34, y + 1)

  text(10, y + 7, fmt(S.stored) .. " / " .. fmt(S.cap) .. " FE", colors.white)
  rtext(W - 1, y + 7, round(S.rod) .. "%", colors.lightBlue)
  local net = S.gen - S.drain
  text(10, y + 8, (net >= 0 and "+" or "") .. fmt(net), net >= 0 and colors.lime or colors.orange)
  text(10 + #fmt(net) + (net >= 0 and 1 or 0), y + 8, " FE/t net", colors.white)
  rtext(W - 1, y + 8, "rods", colors.lightGray)
  local eta
  if math.abs(net) < 1 then eta = "steady"
  elseif net > 0 then eta = "full in " .. fmtTime((S.cap - S.stored) / net / 20)
  else eta = "empty in " .. fmtTime(S.stored / -net / 20) end
  text(10, y + 9, eta, colors.lightGray)

  if withSpark then
    local sp = Canvas.new(26, 4, colors.black)
    graph(sp, hist["1m"].samples, "buf", 100, bufGraphColor)
    for _, p in ipairs({ cfg.bufMin, cfg.bufMax }) do
      local py = sp.ph - round(p / 100 * sp.ph) + 1
      for x = 1, sp.pw, 3 do if sp.p[py] and sp.p[py][x] == colors.black then sp:set(x, py, colors.gray) end end
    end
    for x = 1, sp.pw do if sp.p[sp.ph][x] == colors.black then sp:set(x, sp.ph, colors.gray) end end
    sp:draw(10, y + 10)
    text(10, y + 14, "last 1 min", colors.lightGray)
    rtext(W - 1, y + 14, "now", colors.lightGray)
  end
end

-- core picture, temperatures and fuel text, starting at row y
local function drawCoreBlock(y, compact)
  local o = y - 20
  text(2, 20 + o, "CORE", colors.white)
  rtext(W - 1, 20 + o, "rods " .. round(S.rod) .. "% in", colors.white)
  local core = Canvas.new(23, 8, colors.gray)
  core:rect(3, 3, core.pw - 2, core.ph - 2, colors.black)
  local count = clamp(#S.rods, 1, 12)
  local inner = core.pw - 6
  local gap = 2
  local colW = math.max(1, math.floor((inner - gap * (count + 1)) / count))
  local used = colW * count + gap * (count - 1)
  local startX = 4 + math.floor((inner - used) / 2)
  for i = 1, count do
    local x1 = startX + (i - 1) * (colW + gap)
    local lvl = S.rods[i] or S.rod
    local top, bottom = 4, core.ph - 3
    local hgt = bottom - top + 1
    core:rect(x1, top, x1 + colW - 1, bottom, S.on and colors.yellow or colors.brown)
    core:rect(x1, top, x1 + colW - 1, top + round(lvl / 100 * (hgt - 1)), colors.lightGray)
    core:rect(x1, top, x1 + colW - 1, top, colors.lightBlue)
  end
  core:draw(2, 21 + o)
  local tmax = math.max(cfg.scramTemp, 1)
  vbar(27, 21 + o, 4, 7, S.caseT / tmax * 100, colors.orange):draw(27, 21 + o)
  vbar(32, 21 + o, 4, 7, S.fuelT / tmax * 100, colors.red):draw(32, 21 + o)
  text(27, 28 + o, "CASE", colors.white)
  text(32, 28 + o, "FUEL", colors.white)
  text(2, 29 + o, round(S.caseT) .. " / " .. round(S.fuelT) .. " C", colors.lightGray)
  local coreTxt = (cfg.coreSize ~= "" and (cfg.coreSize .. "  ") or "") .. S.rodCount .. " ctrl rods"
  rtext(W - 1, 29 + o, coreTxt, colors.lightGray)

  if compact then o = o - 1 end
  text(2, 31 + o, "\7", colors.green) text(4, 31 + o, "GEN " .. fmt(S.gen), colors.white)
  local d = "DRAIN " .. fmt(S.drain)
  rtext(W - 1, 31 + o, d, colors.white) text(W - #d - 2, 31 + o, "\7", colors.orange)
  text(2, 32 + o, "fuel " .. round(S.fuel / S.fuelMax * 100) .. "%", colors.lightGray)
  rtext(W - 1, 32 + o, "waste " .. fmt(S.waste) .. " mB", colors.lightGray)
  text(2, 33 + o, "eff " .. (S.fuelUse > 0 and fmt(S.gen / S.fuelUse) or "-") .. " FE/mB", colors.lightGray)
  rtext(W - 1, 33 + o, string.format("%.3f mB/t", S.fuelUse), colors.lightGray)
end

local function drawMain()
  drawBufferBlock(4, 15, true)
  drawCoreBlock(20, false)
end

-- 2x4 monitor: history graphs on top, then buffer and core, all on one page
local function drawMainTall()
  local h = hist[S.range]
  text(2, 4, "BUFFER %", colors.white) text(11, 4, "- rods", colors.lightBlue)
  rangeButtons(4)
  local c = Canvas.new(W - 5, 8, colors.black)
  graph(c, h.samples, "buf", 100, bufGraphColor, 2)
  frame(c, {})
  for _, p in ipairs({ cfg.bufMin, cfg.bufMax }) do
    local py = c.ph - round(p / 100 * c.ph) + 1
    for x = 2, c.pw, 3 do c:set(x, py, colors.white) end
  end
  local n = #h.samples
  if n > 0 then
    local w = c.pw - 1
    for x = 1, w do
      local s = h.samples[math.min(n, math.floor((x - 1) * n / w) + 1)]
      local py = c.ph - round(clamp(s.rod / 100, 0, 1) * (c.ph - 1))
      c:set(x + 1, py, colors.lightBlue)
    end
  end
  c:draw(5, 5)
  text(2, 5, "100", colors.lightGray) text(2, 8, " 50", colors.lightGray) text(2, 12, "  0", colors.lightGray)

  text(2, 14, "FE/t", colors.white)
  text(8, 14, "\7 GEN", colors.green) text(15, 14, "\7 DRAIN", colors.orange)
  local g, maxV = genGraph(7, h.samples)
  g:draw(5, 15)
  rtext(W - 1, 14, "max " .. fmt(maxV), colors.lightGray) text(2, 21, "  0", colors.lightGray)
  text(5, 22, "-" .. S.range, colors.lightGray) rtext(W - 1, 22, "now", colors.lightGray)

  drawBufferBlock(24, 10, false)
  drawCoreBlock(35, true)
end

local function drawGraphs()
  local h = hist[S.range]
  text(2, 4, "BUFFER %", colors.white)
  rangeButtons(4)

  -- rows: buffer 5..13, FE/t 15..22, rods 24..H-6, time axis H-5
  local c = Canvas.new(W - 5, 9, colors.black)
  graph(c, h.samples, "buf", 100, bufGraphColor, 2)
  frame(c, {})
  for _, p in ipairs({ cfg.bufMin, cfg.bufMax }) do
    local y = c.ph - round(p / 100 * c.ph) + 1
    for x = 2, c.pw, 3 do c:set(x, y, colors.white) end
  end
  c:draw(5, 5)
  text(2, 5, "100", colors.lightGray) text(2, 9, " 50", colors.lightGray) text(2, 13, "  0", colors.lightGray)

  text(2, 14, "FE/t", colors.white)
  text(8, 14, "\7 GEN", colors.green) text(15, 14, "\7 DRAIN", colors.orange)
  local g, maxV = genGraph(8, h.samples)
  g:draw(5, 15)
  rtext(W - 1, 14, "max " .. fmt(maxV), colors.lightGray) text(2, 22, "  0", colors.lightGray)

  text(2, 23, "RODS % IN", colors.white)
  local r = Canvas.new(W - 5, math.max(4, H - 29), colors.black)
  graph(r, h.samples, "rod", 100, function() return colors.lightBlue end, 2)
  frame(r, { 50 })
  r:draw(5, 24)
  text(2, 24, "100", colors.lightGray) text(2, 23 + math.ceil(r.ch / 2), " 50", colors.lightGray)
  text(2, 23 + r.ch, "  0", colors.lightGray)
  text(5, 24 + r.ch, "-" .. S.range, colors.lightGray) rtext(W - 1, 24 + r.ch, "now", colors.lightGray)
end

local function drawSettings()
  local function stepper(y, label, value, onMinus, onPlus, minusLbl, plusLbl)
    text(2, y, label, colors.white)
    button(W - 18, y, W - 14, y, minusLbl or "-10", colors.white, colors.gray, onMinus)
    local v = tostring(value)
    text(W - 13 + math.floor((7 - #v) / 2), y, v, colors.lightBlue)
    button(W - 5, y, W - 1, y, plusLbl or "+10", colors.white, colors.gray, onPlus)
  end
  text(2, 4, "BUFFER TARGET", colors.lightGray)
  stepper(6, "MIN", cfg.bufMin .. "%",
    function() cfg.bufMin = clamp(cfg.bufMin - 10, 0, cfg.bufMax - 10) saveCfg() end,
    function() cfg.bufMin = clamp(cfg.bufMin + 10, 0, cfg.bufMax - 10) saveCfg() end)
  stepper(8, "MAX", cfg.bufMax .. "%",
    function() cfg.bufMax = clamp(cfg.bufMax - 10, cfg.bufMin + 10, 100) saveCfg() end,
    function() cfg.bufMax = clamp(cfg.bufMax + 10, cfg.bufMin + 10, 100) saveCfg() end)

  text(2, 11, "MANUAL RODS (turns AUTO off)", colors.lightGray)
  local function manual(d) return function() cfg.auto = false saveCfg() setRods(S.rod + d) end end
  button(2, 13, 6, 15, "-10", colors.white, colors.gray, manual(-10))
  button(8, 13, 11, 15, "-1", colors.white, colors.gray, manual(-1))
  local v = round(S.rod) .. "%"
  text(13 + math.floor((10 - #v) / 2), 14, v, colors.lightBlue)
  button(W - 9, 13, W - 6, 15, "+1", colors.white, colors.gray, manual(1))
  button(W - 4, 13, W, 15, "+10", colors.white, colors.gray, manual(10))

  text(2, 17, "SAFETY", colors.lightGray)
  stepper(19, "Rods in above", cfg.scramTemp .. "C",
    function() cfg.scramTemp = clamp(cfg.scramTemp - 100, 200, 5000) saveCfg() end,
    function() cfg.scramTemp = clamp(cfg.scramTemp + 100, 200, 5000) saveCfg() end, "-100", "+100")
  stepper(21, "Eject waste", cfg.ejectWaste == 0 and "off" or (cfg.ejectWaste .. "mB"),
    function() cfg.ejectWaste = clamp(cfg.ejectWaste - 500, 0, 100000) saveCfg() end,
    function() cfg.ejectWaste = clamp(cfg.ejectWaste + 500, 0, 100000) saveCfg() end, "-500", "+500")

  text(2, 24, "CORE SIZE", colors.lightGray)
  text(2, 25, cfg.coreSize ~= "" and cfg.coreSize or "not set", colors.white)
  rtext(W - 1, 25, "edit reactor.cfg", colors.lightGray)

  button(8, 28, W - 7, 30, "EJECT WASTE NOW", colors.white, colors.red, function() rcall("doEjectWaste") end)
  text(2, 32, "v" .. VERSION, colors.gray)
end

local function drawFooter()
  local y1, y2 = H - 3, H - 1
  -- widths chosen so each label centres exactly: even for ON/AUTO, odd for OFF
  local bw = math.floor((W - 4) / 3)
  if bw % 2 == 1 then bw = bw - 1 end
  local x2 = 2 + bw + 1 + (bw + 1) + 1
  button(2, y1, 1 + bw, y2, "ON", S.on and colors.black or colors.white, S.on and colors.lime or colors.gray,
    function() rcall("setActive", true) end)
  button(3 + bw, y1, 3 + bw * 2, y2, "OFF", S.on and colors.white or colors.black, S.on and colors.gray or colors.red,
    function() rcall("setActive", false) end)
  button(x2, y1, x2 + bw - 1, y2, "AUTO", cfg.auto and colors.black or colors.white,
    cfg.auto and colors.lightBlue or colors.gray, function() cfg.auto = not cfg.auto saveCfg() end)
end

local function draw()
  if not mon then return end
  W, H = mon.getSize()
  TALL = H >= 50
  if TALL and S.tab == "graph" then S.tab = "main" end
  if not win then win = window.create(mon, 1, 1, W, H, false) end
  win.reposition(1, 1, W, H)
  win.setVisible(false)
  buttons = {}
  win.setBackgroundColor(colors.black)
  win.clear()
  drawHeader()
  if not S.ok then
    text(2, 5, S.assembled and "No reactor found." or "Reactor not assembled.", colors.red)
    text(2, 7, "Connect the reactor's computer", colors.white)
    text(2, 8, "port to this computer, or with", colors.white)
    text(2, 9, "wired modems (right-click them).", colors.white)
  elseif S.tab == "main" then if TALL then drawMainTall() else drawMain() end
  elseif S.tab == "graph" then drawGraphs()
  else drawSettings() end
  drawFooter()
  win.setVisible(true)
end

local function touch(x, y)
  for _, b in ipairs(buttons) do
    if x >= b.x1 and x <= b.x2 and y >= b.y1 and y <= b.y2 then b.fn() return true end
  end
  return false
end

---------------------------------------------------------------- main loop
loadCfg()
findPeripherals()
term.clear()
term.setCursorPos(1, 1)
print("Reactor Controller v" .. VERSION)
print("Settings: " .. CFG_FILE)
print("Press Q to stop.")
if not mon then print("No monitor found!") end

local timer = os.startTimer(0)
while true do
  local ev, a, b, c = os.pullEvent()
  if ev == "timer" and a == timer then
    local ok, err = pcall(function()
      readReactor()
      control()
      if S.ok then pushHistory() end
      draw()
    end)
    if not ok then
      term.setCursorPos(1, 5) term.clearLine() write("Error: " .. tostring(err))
      win = nil
      findPeripherals()
    end
    timer = os.startTimer(0.5)
  elseif ev == "monitor_touch" then
    if (not cfg.monitor or a == cfg.monitor) and touch(b, c) then
      pcall(draw)
    end
  elseif ev == "peripheral" or ev == "peripheral_detach" or ev == "monitor_resize" then
    win = nil
    findPeripherals()
  elseif ev == "char" and (a == "q" or a == "Q") then
    if mon then mon.setBackgroundColor(colors.black) mon.clear() end
    term.clear() term.setCursorPos(1, 1)
    print("Reactor Controller stopped. Rods left where they were.")
    break
  end
end
