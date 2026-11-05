-- CarLine, made by Brollix (Discord: Brollix)
-- Dynamic racing line for Assetto Corsa computed from the data of the car you drive
-- (requires Custom Shaders Patch). Copyright (c) 2026 Brollix, see LICENSE.txt.
--
-- How it works:
--  * Reads the track's AI line (fast_lane.ai) every 2 m.
--  * carmodel.lua reads the car's tyres, aero, brakes and engine data and works out how
--    hard it can corner, brake and accelerate at every speed. While you drive, the g-forces
--    the car actually reaches raise that model if it falls short (per car).
--  * From the line's curvature and that model it computes the max speed at
--    every point, then a braking ramp backwards from every corner.
--  * Every frame each block is coloured by YOUR speed vs the allowed speed there:
--    green = margin left, yellow/orange = braking zone coming, red = brake now.
--    Red blocks stand up; as you brake they turn green and fall like dominoes.
--  * Learning: corners are detected automatically. Clean passes faster than the
--    target raise that corner's grip (brake point moves later); going off or
--    spinning lowers it. Saved per car + track + layout.

local CarModel = require('carmodel')
local LineOpt = require('lineopt')

local S = ac.storage({
  show = true,
  tab = 1,
  style = 4,          -- 1 = blocks, 2 = arrows, 3 = solid line, 4 = chevrons
  optimal = true,     -- draw the fastest line for this car (computed) instead of the track's AI line
  edge = 0.2,         -- optimal line: room kept between the tyres and the track edge (m)
  wetClear = 0.9,     -- distance kept between the tyres and the track edges with the road fully wet (m); the edges are slippery when wet
  warnShare = 50,     -- yellow to orange warning before each brake point (red), % of the braking distance
  -- shape of each style, in metres (stand = height of a red block standing up)
  blkW = 0.55, blkL = 0.55, blkStand = 0.55,                 -- blocks
  arrW = 0.66, arrL = 0.50, arrArm = 0.18, arrStand = 0.50,   -- arrows (every 2 m)
  lineW = 0.33,                                              -- line
  chvW = 1.10, chvL = 0.67, chvArm = 0.29, chvStand = 0.50,   -- chevrons
  gap = 4,            -- chevrons: metres between them
  colGo = rgb(0.05, 0.85, 0.00),     -- line colours: margin left
  colWarn = rgb(1.00, 0.85, 0.00),   -- braking zone coming
  colBrake = rgb(1.00, 0.04, 0.02),  -- brake now
  gripMult = 1.00,    -- car data: lateral grip multiplier
  brakeMult = 1.00,   -- car data: braking multiplier
  calibrate = true,   -- car data: raise the model to the g-forces the car actually reaches
  gripG = 1.50,       -- manual: mechanical lateral grip (g)
  brakeG = 1.40,      -- manual: mechanical braking (g)
  aero = 1.00,        -- manual: downforce multiplier
  safety = 0.95,      -- corner speed margin (1.00 = on the limit)
  brakeSafety = 0.95, -- braking margin (1.00 = braking at the limit)
  ahead = 1500,       -- metres of line ahead
  behind = 10,        -- metres of line behind
  height = 0.06,      -- height above the asphalt (m)
  bright = 1.0,       -- brightness (1 = looks white/saturated at any time of day, like an emissive light)
  wetLoss = 0.80,     -- slick tyres: grip lost with the road fully covered in water (wet tyres lose 25% of that)
  nightPreview = false, -- force the night brightness (to tune it in daylight)
  nightBright = 3.0,  -- brightness at full night (blends from the day brightness through twilight)
  domino = true,      -- red blocks stand up and fall when you brake
  waveH = 0.5,        -- line style: how high the red part rises (m, 0 = flat)
  brakeMark = true,   -- marker exactly at the brake point
  markCol = rgb(0.75, 0.30, 1.00),   -- its colour (violet)
  markW = 4.0,                       -- its diameter (m)
  markX = 0, markY = 0, markF = 0,   -- its position against the line: to the right (m), up (m), forward (m)
  markGear = true,                   -- the gear to drop to is written in the circle
  markGearSize = 0.7,                -- size of that number, against the circle (1 = the old size)
  markCount = 1,                     -- how many brake markers are drawn at once (the nearest ones)
  markShrink = true,                 -- it fades as the braking still needed gets smaller
  markPreview = false, markPrev = 20, -- show one on the line ahead of the car to set it up (distance in m)
  hideGameLine = true, -- turn off the game's own ideal line (it overlaps ours)
  soloOnly = true,    -- learn speed from your passes only when no other car is on track (the line keeps learning)
  probe = false,      -- log the physics surface across the track every 30 m to probe.log (Diagnostics)
  configSeen = false, -- the CarLine window (all the settings) has been opened once: the HUD stops pointing at it
  edgeLog = false,    -- wet edge test: log tyre slip by distance to the track edge to wetedge_*.log (Diagnostics)
  fallSpeed = 10,     -- rise/fall animation speed
  page = 1,
})

-- Log: carline.log in the app folder (last 300 lines, kept between sessions). Each distinct error is written
-- once, not every frame. Errors that stop the app from loading at all happen before this runs: those are only
-- in Documents\Assetto Corsa\logs\custom_shaders_patch.log (logs.bat shows CarLine's lines from both).
local Log = { lines = nil, seen = {}, lastError = nil }
function Log.write(kind, text)
  text = tostring(text)
  local key = kind .. '|' .. text
  if Log.seen[key] then return end
  Log.seen[key] = true
  local okDir, dir = pcall(function() return __dirname end)
  local path = (okDir and type(dir) == 'string') and (dir .. '/carline.log') or nil
  if not Log.lines then
    Log.lines = {}
    local okL, old = pcall(function() return path and io.load(path) end)
    if okL and type(old) == 'string' then
      for l in old:gmatch('[^\r\n]+') do Log.lines[#Log.lines + 1] = l end
    end
  end
  local okT, stamp = pcall(os.date, '%Y-%m-%d %H:%M:%S')
  local line = (okT and stamp or '?') .. ' [' .. kind .. '] ' .. text:gsub('\r?\n', '\n    ')
  Log.lines[#Log.lines + 1] = line
  while #Log.lines > 300 do table.remove(Log.lines, 1) end
  if kind == 'error' then Log.lastError = text:match('^[^\n]*') end
  if path then pcall(io.save, path, table.concat(Log.lines, '\n') .. '\n') end
end
-- Runs fn and logs any error with its stack trace
function Log.guard(where, fn, ...)
  local ok, err = xpcall(fn, function(e) return debug and debug.traceback(tostring(e), 2) or tostring(e) end, ...)
  if not ok then Log.write('error', where .. ': ' .. tostring(err)) end
  return ok
end

local STEP = 2.0          -- metres between line points
local AERO_C = 0.0016     -- extra accel per (m/s)^2 at aero = 1 (approx. GT3)
local G = 9.81
local VCAP = 420 / 3.6    -- above any car's top speed, so straights never turn red
local STYLE_NAMES = { 'Blocks', 'Arrows', 'Line', 'Chevrons' }
local ROWS_PER_PAGE = 8

-- UI colours (muted, consistent)
local C = {}
C.green  = rgbm(0.30, 0.85, 0.40, 1)
C.yellow = rgbm(1.00, 0.85, 0.20, 1)
C.orange = rgbm(1.00, 0.55, 0.15, 1)
C.red    = rgbm(1.00, 0.25, 0.20, 1)
C.grey   = rgbm(0.62, 0.66, 0.64, 1)
C.dim    = rgbm(0.62, 0.66, 0.64, 0.6)
C.info   = rgbm(0.55, 0.85, 1.00, 1)
C.title  = rgbm(0.80, 0.92, 0.84, 1)

local N = 0
local P, D, K, VT, VP, VPB, VTB = {}, {}, {}, {}, {}, {}, {}
-- P/DA/KA = AI line. PE/D/K = line actually drawn (AI line + your own corners).
local PE, DA, KA = {}, {}, {}
local SAX, SAZ = {}, {}         -- AI line sideways direction (for lateral offsets)
local OFF = {}                  -- lateral offset of the drawn line from the AI line (m)
local VTA, VPA = {}, {}         -- AI line at the limit (no safety margin) -> virtual time
-- Acceleration the car really has at full throttle, learned per 10 km/h (m/s^2)
local ACCL = {}
local accSmooth, vPrevAcc = 0, nil
local vTopSeen = 0
local aiLapT, aiLapErr = 0, 0     -- AI line virtual lap time and its uncertainty
local bestLapMs = 0               -- your best lap with this car on this track
local TMPT, TMPP = {}, {}
C.violet = rgbm(0.72, 0.52, 1.00, 1)
local OWN_MAX_DEV = 1.5         -- within this many metres of the AI line = "on the AI line"
local GM = {}
local BX, BY, BZ = {}, {}, {}
local FX, FY, FZ = {}, {}, {}
local SX, SZ = {}, {}
local ANG = {}
local Q1, Q2, Q3, Q4 = vec3(), vec3(), vec3(), vec3()
local PAL = {}
local KC = {}             -- colour index of each drawn block, this frame
local PAL_STEPS = 128      -- colour steps from clear to brake (fine enough that no banding or stair-steps show)
local frameDt = 0.016

local ready, err, built = false, nil, false
local ci, v = 1, 0
local brakeIn = nil
local hudText, hudColor = '', C.green
local nextCornerKmh, nextCornerDist = nil, nil

local CORN = {}
local ZONE = {}
local saveKey = 'default'
local learnMsg, learnMsgTime = '', -100
local mapMinX, mapMaxX, mapMinZ, mapMaxZ = 0, 1, 0, 1
local MX, MZ = {}, {}      -- track points rotated for the map
local mapLayout = nil      -- cached label positions for the current map size

local applyLines   -- defined further down (needs the track build helpers)

local function idx(i) return ((i - 1) % N) + 1 end
local function fwdSteps(from, to) return (to - from) % N end

local function field(obj, name)
  local ok, val = pcall(function() return obj[name] end)
  if ok then return val end
  return nil
end

-- Shapes in metres: quads as { x1, y1, ..., x4, y4 }, x sideways, y forward from the line point.
-- 3 (line) has no shape.
local SHAPES = {}
local SHAPE_LEN, SHAPE_STAND = {}, {}

-- V pointing forward: full width w, length len (rear tips to apex), arm thickness t, starting at y0
local function vee(w, len, t, y0)
  t = math.min(t, len * 0.9)
  local hw, top = w / 2, y0 + len
  local y = top - len + t      -- top edge of the arm ends
  return {
    { -hw, y - t, -hw, y, 0, top, 0, top - t },
    { hw, y - t, hw, y, 0, top, 0, top - t },
  }
end

local function buildShapes()
  SHAPES[1] = { { -S.blkW / 2, 0, S.blkW / 2, 0, S.blkW / 2, S.blkL, -S.blkW / 2, S.blkL } }
  SHAPES[2] = vee(S.arrW, S.arrL, S.arrArm, 0)
  SHAPES[4] = vee(S.chvW, S.chvL, S.chvArm, 0)
  SHAPE_LEN[1], SHAPE_LEN[2], SHAPE_LEN[4] = S.blkL, S.arrL, S.chvL
  SHAPE_STAND[1], SHAPE_STAND[2], SHAPE_STAND[4] = S.blkStand, S.arrStand, S.chvStand
end
buildShapes()

local STOPS = {
  { 0.00, 0.05, 0.85, 0.00 },
  { 0.40, 1.00, 0.85, 0.00 },
  { 0.70, 1.00, 0.45, 0.00 },
  { 1.00, 1.00, 0.04, 0.02 },
}
local function paletteColor(t)
  for s = 1, #STOPS - 1 do
    local a, b = STOPS[s], STOPS[s + 1]
    if t <= b[1] then
      local u = (t - a[1]) / (b[1] - a[1])
      return a[2] + (b[2] - a[2]) * u, a[3] + (b[3] - a[3]) * u, a[4] + (b[4] - a[4]) * u
    end
  end
  local last = STOPS[#STOPS]
  return last[2], last[3], last[4]
end

local function buildPalette()
  -- go -> warn -> halfway to brake (orange with the default colours) -> brake
  local g, w, b = S.colGo, S.colWarn, S.colBrake
  STOPS = {
    { 0.00, g.r, g.g, g.b },
    { 0.40, w.r, w.g, w.b },
    { 0.70, (w.r + b.r) / 2, (w.g + b.g) / 2, (w.b + b.b) / 2 },
    { 1.00, b.r, b.g, b.b },
  }
  for k = 0, PAL_STEPS do
    local r, g, b = paletteColor(k / PAL_STEPS)
    -- at night the line is boosted so it glows like an emissive light (PAL.night: 0 day .. 1 night)
    local nb = PAL.night or 0
    -- the night slider counts 5x: at night the exposure is high and the same number looked ~5 times weaker,
    -- so "5" in the UI now looks like 5x the day line
    -- geometric blend (equal steps in perceived brightness), so dusk/dawn never dips below either setting
    local dayB, nightB = math.max(0.05, S.bright), math.max(0.05, (S.nightBright or S.bright) * 5)
    local m = dayB * (nightB / dayB) ^ nb
    PAL.dayB, PAL.nightB, PAL.m = dayB, nightB, m   -- shown in Settings
    PAL[k] = rgbm(r * m, g * m, b * m, 1)
    local mc = S.markCol
    PAL.mark = rgbm(mc.r * m, mc.g * m, mc.b * m, 1)   -- brake point marker
  end
end

local function buildGeometry()
  for i = 1, N do
    local a, b = PE[i], PE[idx(i + 1)]
    local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
    local lh = math.max(1e-4, math.sqrt(dx * dx + dz * dz))
    local l3 = math.max(1e-4, math.sqrt(dx * dx + dy * dy + dz * dz))
    BX[i], BY[i], BZ[i] = a.x, a.y + S.height, a.z
    FX[i], FY[i], FZ[i] = dx / l3, dy / l3, dz / l3
    SX[i], SZ[i] = dz / lh, -dx / lh
    ANG[i] = ANG[i] or 0
  end
end

-- Car model (carmodel.lua): lateral, braking and acceleration capability per speed
local model, modelErr = nil, nil
local CAL = { lat = 1, brake = 1 }   -- learned from the g-forces the car reaches (per car)

local function usingCar() return model ~= nil end   -- grip, braking and acceleration always come from the car's data

-- Max lateral acceleration (m/s^2) at a speed
local function latAcc(v)
  if usingCar() then return model.lat(v) * S.gripMult * CAL.lat end
  return S.gripG * G + AERO_C * S.aero * v * v
end

-- Max braking deceleration (m/s^2) at a speed
local function brakeAcc(v)
  if usingCar() then return model.brake(v) * S.brakeMult * CAL.brake end
  return S.brakeG * G + AERO_C * S.aero * v * v
end

local function accelAt(v)
  local b = math.floor(v * 3.6 / 10)
  local a = ACCL[b]
  if a and a > 0.3 then return a end
  if usingCar() then return model.accel(v) end
  -- default until learned: roughly a GT3 (about 0.9 g low down, fading near top speed)
  local vt = math.max(60, vTopSeen > 40 and vTopSeen * 1.03 or 300 / 3.6)
  return math.max(0.3, 0.9 * G * (1 - (v / vt) ^ 2))
end

-- Highest speed where the available lateral grip covers the curvature (k * v^2)
local function cornerSpeed(k, mult)
  -- on a wet road the car model also gives a top speed for the straights (aquaplaning)
  local cap = (usingCar() and model and model.vWetCap) or VCAP
  if cap > VCAP then cap = VCAP end
  if latAcc(cap) * mult >= k * cap * cap then return cap end
  local lo, hi = 0, cap
  for _ = 1, 22 do
    local mid = (lo + hi) * 0.5
    if latAcc(mid) * mult >= k * mid * mid then lo = mid else hi = mid end
  end
  return lo
end

-- Max speed from curvature + braking ramp computed backwards.
-- sf is the corner speed margin, sb the braking margin.
-- withAccel also limits how fast the car can accelerate out of corners.
-- gs scales grip and braking (used to estimate the uncertainty).
local function profileInto(vt, vp, kk, dd, sf, sb, useGM, withAccel, gs)
  gs = gs or 1
  for i = 1, N do
    local gm = (useGM and (GM[i] or 1) or 1) * gs
    local vmax = cornerSpeed(kk[i], sf * gm)
    vt[i] = vmax
    vp[i] = vmax
  end
  for _ = 1, 2 do
    for i = N, 1, -1 do
      local nv = vp[idx(i + 1)]
      local a = sb * gs * brakeAcc(nv) * ((useGM and PAL.bm and PAL.bm[i]) or 1)
      local lim = math.sqrt(nv * nv + 2 * a * dd[i])
      if lim < vp[i] then vp[i] = lim end
    end
  end
  if withAccel then
    for _ = 1, 2 do
      for i = 1, N do
        local pv = vp[i]
        local j = idx(i + 1)
        local lim = math.sqrt(pv * pv + 2 * accelAt(pv) * dd[i])
        if lim < vp[j] then vp[j] = lim end
      end
    end
  end
end

local function lapTimeOf(vp, dd)
  local t = 0
  for i = 1, N do t = t + dd[i] / math.max(1, vp[i]) end
  return t
end

-- Drawn line (with learning) + AI line at the limit (for the virtual time)
local function computeProfile()
  profileInto(VT, VP, K, D, S.safety, S.brakeSafety, true)
  profileInto(VTA, VPA, KA, DA, 1.0, 1.0, true, true)
  aiLapT = lapTimeOf(VPA, DA)
  -- uncertainty: same lap with grip/braking 7% lower and higher
  profileInto(TMPT, TMPP, KA, DA, 1.0, 1.0, true, true, 0.93)
  local slow = lapTimeOf(TMPP, DA)
  profileInto(TMPT, TMPP, KA, DA, 1.0, 1.0, true, true, 1.07)
  local fast = lapTimeOf(TMPP, DA)
  aiLapErr = math.abs(slow - fast) / 2
end

-- Untrained AI line (reference for the Brake column)
local function profileBase()
  profileInto(VTB, VPB, KA, DA, S.safety, S.brakeSafety, false)
end

local function recomputeAll()
  computeProfile()
  profileBase()
end

---------------------------------------------------------------------------
-- Learning
---------------------------------------------------------------------------

local function sanitize(s)
  s = tostring(s or 'x')
  return (s:gsub('[^%w%-_]', '_'))
end

local function dataFolder()
  local ok, dir = pcall(function() return __dirname end)
  if ok and type(dir) == 'string' and #dir > 0 then return dir end
  local ok2, dir2 = pcall(function() return ac.getFolder(ac.FolderID.ACApps) .. '/lua/CarLine' end)
  if ok2 and dir2 then return dir2 end
  return '.'
end

local function writeFile(path, text)
  if io and io.save then
    local ok = pcall(io.save, path, text)
    if ok then return true end
  end
  local ok, f = pcall(io.open, path, 'w')
  if ok and f then f:write(text) f:close() return true end
  return false
end

local function readFile(path)
  if io and io.load then
    local ok, r = pcall(io.load, path)
    if ok and type(r) == 'string' and #r > 0 then return r end
  end
  local ok, f = pcall(io.open, path, 'r')
  if ok and f then
    local s = f:read('*a')
    f:close()
    return s
  end
  return nil
end

local function learnPath(suffix)
  return dataFolder() .. '/learn_' .. saveKey .. (suffix or '') .. '.txt'
end

local function setMsg(m)
  learnMsg = m
  learnMsgTime = os.clock()
end

---------------------------------------------------------------------------
-- Car model: built from the car's data, rebuilt when live inputs change
---------------------------------------------------------------------------

local carId = 'car'
local modelInputs = {}
local calCheckTime, modelCheckTime = 0, 0
local rebuildModel, loadCalibration, resetCalibration, trackCalibration, applyCalibration

-- The rest of this section is in a do ... end block (LuaJIT: at most 200 locals alive at once)
do

local modelKey = nil
local CAL_MAX = 1.30                 -- calibration never raises the model more than this
local SEEN_LAT, SEEN_BRK = {}, {}    -- highest sustained g reached per 10 km/h (m/s^2), this session
local latF, brkF = 0, 0              -- filtered lateral g and braking deceleration

local function carSource()
  local function ini(name)
    local ok, cfg = pcall(ac.INIConfig.carData, 0, name)
    if ok and cfg and cfg.sections and next(cfg.sections) then return cfg end
    return nil
  end
  local function lut(name)
    local ok, l = pcall(ac.DataLUT11.carData, 0, name)
    if ok and l then
      local ok2, x = pcall(function() return l:getPointInput(0) end)
      if ok2 and type(x) == 'number' and x == x then return l end
    end
    return nil
  end
  return { ini = ini, lut = lut }
end

local function liveInputs(car)
  local o = { wingAngles = {} }
  o.compound = field(car, 'compoundIndex')
  o.fuel = field(car, 'fuel')
  local bias = field(car, 'brakeBias')
  if type(bias) == 'number' and bias > 0.2 and bias < 0.95 then o.brakeBias = bias end
  local absMode = field(car, 'absMode')
  if type(absMode) == 'number' then o.abs = absMode > 0 end
  local sim = ac.getSim()
  local rg = field(sim, 'roadGrip')
  if type(rg) == 'number' and rg > 0.5 then
    -- the game's road grip ignores rain; the model takes the water on the road off it, depending on the
    -- tyre (in steps of 5% so the model isn't rebuilt for every tiny change)
    local water = field(sim, 'rainWater')
    o.water = type(water) == 'number' and math.floor(math.min(1, math.max(0, water)) * 20 + 0.5) / 20 or 0
    o.wetLoss = S.wetLoss or 0
    o.live = o.water > 0.02 and math.floor(math.min(1.3, math.max(0.6, PAL.live or 1)) * 20 + 0.5) / 20 or 1   -- see PAL.trackSlip
    o.roadGrip = rg
  end
  for i = 0, 12 do
    local ok, val = pcall(ac.getSetupSpinnerValue, 'WING_' .. i, -9999)
    if ok and type(val) == 'number' and val ~= -9999 then o.wingAngles[i] = val end
  end
  return o
end

local function inputsKey(o)
  local w = {}
  for i = 0, 12 do
    if o.wingAngles[i] then w[#w + 1] = i .. '=' .. o.wingAngles[i] end
  end
  return string.format('%s|%d|%.2f|%s|%.3f|%s|%.2f|%.2f|%.2f', tostring(o.compound), math.floor((o.fuel or 0) / 5),
    o.brakeBias or 0, tostring(o.abs), o.roadGrip or 1, table.concat(w, ','), o.water or 0, o.wetLoss or 0, o.live or 1)
end

-- Returns true if the model changed (force: rebuild even if nothing changed)
function rebuildModel(car, force)
  if not car then return false end
  local o = liveInputs(car)
  local key = inputsKey(o)
  if key == modelKey and not force then return false end
  modelKey, modelInputs = key, o
  local ok, m, e = pcall(CarModel.build, carSource(), o)
  if ok and m then
    model, modelErr = m, nil
    local i = m.info
    Log.write('info', string.format('car model %s: %s, %.0f kg, mu %.2f/%.2f, ClA %.2f, CdA %.2f, ABS %s, top %.0f km/h, grip used %.3f (wet tyre %s), aquaplaning from %.0f km/h, wet top speed %s (inputs %s)',
      carId, tostring(i.compound), i.mass, i.muF, i.muR, i.claF + i.claR, i.cda, tostring(i.abs), m.vTop * 3.6,
      i.gripUsed or 0, tostring(i.wetTyre), (i.vHydro or 0) * 3.6,
      m.vWetCap and string.format('%.0f km/h', m.vWetCap * 3.6) or 'none', key))
    Log.write('info', 'compounds ' .. carId .. ': ' .. tostring(i.compounds))
    if m.gearFor then
      local t = {}
      for _, kmh in ipairs({ 50, 80, 110, 150, 200, 250 }) do
        local g, rpm = m.gearFor(kmh / 3.6)
        t[#t + 1] = string.format('%d km/h: %s (%.0f rpm)', kmh, g and tostring(g) or '-', rpm or 0)
      end
      Log.write('info', 'gear for a corner at ' .. table.concat(t, ', '))
    end
  else
    model, modelErr = nil, tostring(ok and e or m)
    Log.write('error', 'car model ' .. carId .. ': ' .. modelErr)
  end
  return true
end

local function calPath() return dataFolder() .. '/calib_' .. sanitize(carId) .. '.txt' end

function loadCalibration()
  CAL.lat, CAL.brake = 1, 1
  SEEN_LAT, SEEN_BRK = {}, {}
  local text = readFile(calPath())
  if text then
    local a, b = text:match('([%d%.]+);([%d%.]+)')
    CAL.lat = math.min(CAL_MAX, math.max(1, tonumber(a) or 1))
    CAL.brake = math.min(CAL_MAX, math.max(1, tonumber(b) or 1))
  end
end

local function saveCalibration()
  writeFile(calPath(), string.format('%.4f;%.4f', CAL.lat, CAL.brake))
end

function resetCalibration()
  CAL.lat, CAL.brake = 1, 1
  SEEN_LAT, SEEN_BRK = {}, {}
  saveCalibration()
end

-- Records the highest g-forces the car holds for a moment (kerbs, bumps and crashes filtered out)
function trackCalibration(car, dt)
  if not model or not S.calibrate then return end
  if field(ac.getSim(), 'isPaused') then return end
  local acc = field(car, 'acceleration')
  local wo = field(car, 'wheelsOutside')
  if not acc or v < 12 or (type(wo) == 'number' and wo > 0) then
    latF, brkF = 0, 0
    return
  end
  local k = math.min(1, dt / 0.35)
  latF = latF + (math.abs(acc.x) * G - latF) * k
  local brk = field(car, 'brake') or 0
  brkF = brkF + ((brk > 0.5 and math.max(0, -accSmooth) or 0) - brkF) * k
  local b = math.floor(v * 3.6 / 10)
  if latF > (SEEN_LAT[b] or 0) and latF < model.lat(v) * CAL_MAX then SEEN_LAT[b] = latF end
  if brkF > (SEEN_BRK[b] or 0) and brkF < model.brake(v) * CAL_MAX then SEEN_BRK[b] = brkF end
end

local function seenRatio(seen, fn)
  local best = 1
  for b, a in pairs(seen) do
    local m = fn((b + 0.5) * 10 / 3.6)
    if m > 1 then best = math.max(best, a / m) end
  end
  return math.min(CAL_MAX, best)
end

-- Raises the model when the car does more than it predicts. Returns true if it changed.
function applyCalibration()
  if not model then return false end
  local lat = math.max(CAL.lat, seenRatio(SEEN_LAT, model.lat))
  local brake = math.max(CAL.brake, seenRatio(SEEN_BRK, model.brake))
  if lat - CAL.lat < 0.01 and brake - CAL.brake < 0.01 then return false end
  CAL.lat, CAL.brake = lat, brake
  saveCalibration()
  setMsg(string.format('Car is stronger than its data: grip x%.2f, braking x%.2f', lat, brake))
  return true
end

end

local function applyGM()
  for i = 1, N do GM[i] = 1 end
  -- braking factor per point (learned: how much harder than the model you really slow down before a corner)
  local bm = PAL.bm
  if not bm then bm = {} PAL.bm = bm end
  for i = 1, N do bm[i] = 1 end
  for _, c in ipairs(CORN) do
    if (c.bmult or 1) > 1.0001 then
      for o = -c.zsOff, 0 do
        local j = idx(c.m + o)
        if c.bmult > bm[j] then bm[j] = c.bmult end
      end
    end
  end
  for _, c in ipairs(CORN) do
    if math.abs(c.mult - 1) > 1e-4 then
      local taper = 8
      for o = -c.infL - taper, c.infR + taper do
        local w = 1
        if o < -c.infL then w = 1 - (-c.infL - o) / taper
        elseif o > c.infR then w = 1 - (o - c.infR) / taper end
        local j = idx(c.m + o)
        GM[j] = GM[j] + (c.mult - 1) * w
      end
    end
  end
end

-- Where braking starts for this corner (metres before the apex) in a profile
local function brakeDistance(c, vp)
  local d = 0
  for o = 1, math.floor(1500 / STEP) do
    local j = idx(c.m - o)
    d = d + D[j]
    if vp[j] >= c.vEntry * 0.995 then return d end
  end
  return d
end

-- Metres the brake point moved vs. the untrained line (+ = later braking)
-- Metres the brake point moved vs. the untrained line (+ = later braking).
-- The braking ramp keeps its shape, so for the same approach speed it shifts by
-- (v_learned^2 - v_base^2) / (2 * decel at the apex). Only this corner counts.
local function brakeShift(c)
  local vl, vb = VT[c.m], VTB[c.m] or VT[c.m]
  local vm = math.max(vl, vb)
  local a = S.brakeSafety * brakeAcc(vm)
  return (vl * vl - vb * vb) / (2 * math.max(1, a))
end

local function serialize()
  local t = { 'N;' .. N }
  for _, c in ipairs(CORN) do
    t[#t + 1] = string.format('%d;%.5f;%d;%d;%.3f;%.4f;%.4f;%d;%.4f;%.4f;%.4f;%d;%d;%.4f', c.m, c.mult, c.passes,
      c.clean, c.bestV, c.bestT, c.baseSum, c.baseN, c.lastT, c.ownT, c.aiBestT, c.useOwn and 1 or 0, c.ownStart or 0,
      c.bmult or 1)
  end
  local acc = {}
  for b = 0, 40 do acc[#acc + 1] = string.format('%.3f', ACCL[b] or 0) end
  t[#t + 1] = 'A;' .. string.format('%.2f', vTopSeen) .. ';' .. table.concat(acc, ',')
  t[#t + 1] = 'B;' .. string.format('%d', bestLapMs)
  for _, c in ipairs(CORN) do
    if c.own then
      local parts = {}
      for i2, o in ipairs(c.own) do parts[i2] = string.format('%.2f', o) end
      t[#t + 1] = 'L;' .. c.m .. ';' .. table.concat(parts, ',')
    end
  end
  return table.concat(t, '\n')
end

local function deserialize(text)
  if not text then return false end
  local lines = {}
  for line in text:gmatch('[^\r\n]+') do lines[#lines + 1] = line end
  if #lines == 0 or lines[1] ~= 'N;' .. N then return false end
  local byM = {}
  for _, c in ipairs(CORN) do byM[c.m] = c end
  for li = 2, #lines do
    local f = {}
    for part in lines[li]:gmatch('[^;]+') do f[#f + 1] = part end
    local c = f[1] and byM[tonumber(f[1])]
    if c and #f >= 5 then
      c.mult = tonumber(f[2]) or 1
      c.passes = tonumber(f[3]) or 0
      c.clean = tonumber(f[4]) or 0
      c.bestV = tonumber(f[5]) or 0
      c.bestT = tonumber(f[6]) or 0
      c.baseSum = tonumber(f[7]) or 0
      c.baseN = tonumber(f[8]) or 0
      c.lastT = tonumber(f[9]) or 0
      c.ownT = tonumber(f[10]) or 0
      c.aiBestT = tonumber(f[11]) or 0
      c.useOwn = f[12] == '1'
      c.ownStart = tonumber(f[13]) or 0
      c.bmult = tonumber(f[14]) or 1
    elseif f[1] == 'A' and f[2] and f[3] then
      vTopSeen = tonumber(f[2]) or 0
      local b = 0
      for num in f[3]:gmatch('[^,]+') do
        local a = tonumber(num) or 0
        ACCL[b] = a > 0 and a or nil
        b = b + 1
      end
    elseif f[1] == 'B' and f[2] then
      bestLapMs = tonumber(f[2]) or 0
    elseif f[1] == 'L' and f[2] and f[3] then
      local cc = byM[tonumber(f[2])]
      if cc then
        cc.own = {}
        for num in f[3]:gmatch('[^,]+') do cc.own[#cc.own + 1] = tonumber(num) or 0 end
      end
    end
  end
  for _, c in ipairs(CORN) do
    if c.useOwn and not c.own then c.useOwn = false end
  end
  return true
end

local function saveLearning(suffix)
  return writeFile(learnPath(suffix), serialize())
end

local function resetCorners()
  for _, c in ipairs(CORN) do
    c.mult, c.passes, c.clean, c.bestV, c.last = 1, 0, 0, 0, ''
    c.bmult, c.pend = 1, nil
    c.bestT, c.baseSum, c.baseN, c.lastT, c.lastDelta = 0, 0, 0, 0, nil
    c.ownT, c.aiBestT, c.useOwn, c.own, c.ownStart, c.aiVirtT = 0, 0, false, nil, 0, 0
  end
  bestLapMs = 0
end

local function resetLines()
  for _, c in ipairs(CORN) do
    c.ownT, c.useOwn, c.own, c.ownStart = 0, false, nil, 0
  end
end

local function loadLearning(suffix)
  resetCorners()
  local ok = deserialize(readFile(learnPath(suffix)))
  applyGM()
  applyLines()
  computeProfile()
  return ok
end

local function buildCorners()
  CORN = {}
  for i = 1, N do ZONE[i] = nil end
  local win = math.floor(60 / STEP)
  for i = 1, N do
    local vi = VT[i]
    if vi < 240 / 3.6 then
      local isMin = true
      for o = -win, win do
        if o ~= 0 then
          local vo = VT[idx(i + o)]
          if vo < vi or (vo == vi and o < 0) then isMin = false break end
        end
      end
      if isMin then
        local before = 0
        for o = 1, math.floor(300 / STEP) do
          local vo = VT[idx(i - o)]
          if vo > before then before = vo end
        end
        if before > vi * 1.12 then
          CORN[#CORN + 1] = { m = i, mult = 1, bmult = 1, passes = 0, clean = 0, bestV = 0, last = '', vEntry = before,
            bestT = 0, baseSum = 0, baseN = 0, lastT = 0,
            ownT = 0, aiBestT = 0, useOwn = false, own = nil, ownStart = 0, aiVirtT = 0 }
        end
      end
    end
  end
  table.sort(CORN, function(a, b) return a.m < b.m end)
  local nC = #CORN
  local cum, acc = {}, 0
  for i = 1, N do cum[i] = acc acc = acc + D[i] end
  for id, c in ipairs(CORN) do
    c.id = id
    c.km = cum[c.m] / 1000
    local prev = CORN[((id - 2) % nC) + 1]
    local nxt = CORN[(id % nC) + 1]
    local gapPrev = nC > 1 and fwdSteps(prev.m, c.m) or N
    local gapNext = nC > 1 and fwdSteps(c.m, nxt.m) or N
    c.zsOff = math.min(math.floor(250 / STEP), math.floor(gapPrev / 2))
    c.zeOff = math.min(math.floor(80 / STEP), math.floor(gapNext / 2) - 1)
    local lim = VT[c.m] * 1.25
    local maxW = math.floor(120 / STEP)
    c.infL, c.infR = 0, 0
    while c.infL < maxW and VT[idx(c.m - c.infL - 1)] < lim do c.infL = c.infL + 1 end
    while c.infR < maxW and VT[idx(c.m + c.infR + 1)] < lim do c.infR = c.infR + 1 end
    for o = -c.zsOff, c.zeOff do ZONE[idx(c.m + o)] = id end
  end
end

local pass = nil
local prevCi = nil

-- Seconds saved in this corner since learning started (baseline = avg of first 3 clean passes)
local function cornerGain(c)
  if c.baseN < 1 or c.bestT <= 0 then return nil end
  return c.baseSum / c.baseN - c.bestT
end

local function totalGain()
  local sum, n = 0, 0
  for _, c in ipairs(CORN) do
    local g = cornerGain(c)
    if g then sum, n = sum + g, n + 1 end
  end
  return sum, n
end

local function recordTime(c, t, clean)
  c.lastT = t
  c.lastDelta = (c.bestT > 0) and (t - c.bestT) or nil
  if clean then
    if c.baseN < 3 then
      c.baseSum = c.baseSum + t
      c.baseN = c.baseN + 1
    end
    if c.bestT <= 0 or t < c.bestT then c.bestT = t end
  end
end

-- Timed stretch of a corner: from the timer gate to the end of its zone
local function timedRange(c) return -(c.zsOff - 16), c.zeOff end

-- How long the AI line takes over the timed stretch at the limit (no safety margin)
local function aiVirtualTime(c)
  local k0, k1 = timedRange(c)
  local t = 0
  for k = k0, k1 do
    local j = idx(c.m + k)
    t = t + DA[j] / math.max(1, VPA[j])
  end
  return t
end

-- Turns the recorded lateral offsets of a pass into a smooth line over the corner zone
local function buildOwnLine(rec, k0, k1)
  local known = {}
  for k = k0, k1 do if rec[k] then known[#known + 1] = k end end
  if #known < (k1 - k0) * 0.3 then return nil end
  local arr, ki = {}, 1
  for k = k0, k1 do
    while known[ki + 1] and known[ki + 1] <= k do ki = ki + 1 end
    local a, b = known[ki], known[ki + 1]
    local val
    if k <= known[1] then val = rec[known[1]]
    elseif not b then val = rec[a]
    else val = rec[a] + (rec[b] - rec[a]) * (k - a) / (b - a) end
    arr[#arr + 1] = val
  end
  local sm = {}
  for t = 1, #arr do
    local sum, n = 0, 0
    for o = -4, 4 do
      local x = arr[t + o]
      if x then sum, n = sum + x, n + 1 end
    end
    sm[t] = sum / n
  end
  return sm
end

-- Decide whether your line replaces the AI line in this corner (or goes back to AI).
-- Your line only wins if a clean pass beats BOTH the AI line's virtual time at the
-- limit AND your own best real time while following the AI line.
local function judgeLine(c, p)
  c.aiVirtT = aiVirtualTime(c)
  if p.maxDev <= OWN_MAX_DEV then
    if c.aiBestT <= 0 or p.t < c.aiBestT then c.aiBestT = p.t end
    if c.useOwn and p.t < c.ownT then
      c.useOwn = false
      return string.format('C%d: AI line is faster again (%.2f s), switched back', c.id, p.t)
    end
    return nil
  end
  if c.aiBestT > 0 and p.t < c.aiVirtT and p.t < c.aiBestT and (not c.useOwn or p.t < c.ownT) then
    local zs = -c.zsOff
    local own = buildOwnLine(p.rec, zs, c.zeOff)
    if own then
      c.own, c.ownStart, c.ownT, c.useOwn = own, zs, p.t, true
      return string.format('C%d: your line adopted! %.2f s vs AI %.2f s (virtual)', c.id, p.t, c.aiVirtT)
    end
  end
  return nil
end

-- Instant learning, provisional first and confirmed later. A clean pass shows two things: the speed carried
-- through the corner and how late it braked and still made it (the braking factor, from the points of the
-- braking ramp where you were above the line, i.e. in the red). Both apply at once, at the apex, with weight
-- W_APEX; the weight grows by W_STEP with each checkpoint (the next corners' apexes) passed cleanly, and
-- completing the lap confirms it. An off or a spin in that corner takes it back.
local LRN = { W_APEX = 0.7, W_STEP = 0.1 }

function LRN.settle(c)
  local pd = c.pend
  if not pd then return end
  c.mult = pd.m0 + (pd.m1 - pd.m0) * pd.w
  c.bmult = pd.b0 + (pd.b1 - pd.b0) * pd.w
  if pd.w >= 1 then c.pend = nil end
end

function LRN.gain(r) return math.max(r * r * 1.01 - 1, 0.005) end

-- Starts (or restarts) the provisional update of corner c from what pass p has shown. True if it changed.
function LRN.provisional(c, p)
  local t0, m0, b0 = VT[c.m], c.mult, c.bmult or 1
  local m1, b1 = m0, b0
  local r = p.minV / t0
  if r >= 1.0 then m1 = math.min(1.50, m0 * (1 + LRN.gain(r))) end
  local q = 1
  for k = -c.zsOff, -1 do
    local vk = p.vrec[k]
    if vk then
      local vpj = VP[idx(c.m + k)]
      local den = vpj * vpj - t0 * t0
      if vpj > t0 * 1.10 and den > 100 and vk > vpj then
        local qq = (vk * vk - p.minV * p.minV) / den
        if qq > q then q = qq end
      end
    end
  end
  if q > 1.02 then b1 = math.min(1.5, b0 * q) end
  if m1 == m0 and b1 == b0 then return false end
  c.pend = { m0 = m0, b0 = b0, m1 = m1, b1 = b1, t0 = t0, w = LRN.W_APEX, pass = p }
  LRN.settle(c)
  c.last = 'faster'
  return true
end

-- Track sectors (ac.getSim().lapSplits: normalized positions of the splits) as the checkpoints, as track point
-- indexes. Empty when the game gives none: then the apex of each next corner is the checkpoint.
function LRN.splits()
  local now = os.clock()
  if PAL.spl and PAL.splN == N and (#PAL.spl > 0 or now - (PAL.splAt or 0) < 10) then return PAL.spl end
  local out = {}
  local okS, sim = pcall(ac.getSim)
  local t = okS and sim and sim.lapSplits
  if t then
    local okN, n = pcall(function() return #t end)
    for i = 0, (okN and n or 0) do
      local okV, x = pcall(function() return t[i] end)
      if okV and type(x) == 'number' and x > 0.01 and x < 0.99 then out[#out + 1] = idx(math.floor(x * N) + 1) end
    end
  end
  PAL.spl, PAL.splN, PAL.splAt = out, N, now
  return out
end

-- Weight gained per sector crossed: two sectors passed cleanly confirm it, however many sectors there are
function LRN.sectorStep(nSplits) return math.min(0.5, 2 * (1 - LRN.W_APEX) / (nSplits + 1)) end

-- A checkpoint was passed cleanly: every pending update (except the corner being driven) gains weight.
function LRN.advance(except, step)
  local any = false
  for _, c in ipairs(CORN) do
    local pd = c.pend
    if pd and c ~= except then
      pd.w = math.min(1, pd.w + (step or LRN.W_STEP))
      LRN.settle(c)
      any = true
    end
  end
  return any
end

-- Lap completed: everything pending is confirmed. True if there was anything.
function LRN.confirmAll()
  local any = false
  for _, c in ipairs(CORN) do
    if c.pend then
      c.pend.w = 1
      LRN.settle(c)
      any = true
    end
  end
  return any
end

local function evaluatePass(p)
  local c = p.c
  local lineMsg = nil
  if p.timing and p.t > 0.3 and not (p.off or p.spin) then
    lineMsg = judgeLine(c, p)
  end
  local timed = p.timing and p.t > 0.3
  if timed then recordTime(c, p.t, not (p.off or p.spin)) end
  local target = VT[c.m]
  -- carline.log: the gear the brake marker suggested for this corner against what the driver did, to tune the rule.
  -- "line apex" is the speed the suggestion was made for; "model at your min" is what the rule says for the speed
  -- you really reached, so a wrong apex speed and a wrong rule can be told apart
  if usingCar() and model.gearFor and p.minV < 1e8 then
    pcall(function()
      local vLine = PAL.apexSpeed(idx(c.m - c.zsOff))
      local gLine, rLine = model.gearFor(vLine)
      local gYou, rYou = model.gearFor(p.minV)
      Log.write('gear', string.format('C%d: marker %s (line apex %.0f km/h, %.0f rpm) | you: min %.0f km/h, in gear %s | model at your min: %s (%.0f rpm)%s',
        c.id, tostring(gLine), vLine * 3.6, rLine or 0, p.minV * 3.6, tostring(p.gear), tostring(gYou), rYou or 0,
        (p.off or p.spin) and ' | off/spin' or ''))
    end)
  end
  local before = brakeShift(c)
  c.passes = c.passes + 1
  if p.traffic then
    c.last = 'traffic'   -- other cars on track: this pass doesn't change the speed; the lateral line still learns
    if not (p.off or p.spin) then c.clean = c.clean + 1 end   -- it still was a clean pass
  elseif p.off or p.spin then
    local pd = c.pend
    if pd and pd.pass == p then c.mult, c.bmult, c.pend = pd.m0, pd.b0, nil end   -- take back the provisional
    c.mult = math.max(0.70, c.mult * (1 - 0.04))
    c.last = p.spin and 'spin' or 'off track'
  else
    c.clean = c.clean + 1
    if p.minV > c.bestV then c.bestV = p.minV end
    local pd = c.pend
    local done = false
    if pd and pd.pass == p then
      -- already provisional since the apex: refresh the corner speed with the final minimum of the zone
      local r = p.minV / pd.t0
      pd.m1 = r >= 1.0 and math.min(1.50, pd.m0 * (1 + LRN.gain(r))) or pd.m0
      LRN.settle(c)
      c.last = 'faster'
      done = true
    elseif LRN.provisional(c, p) then
      done = true
    end
    if not done then
      -- corner speed goes with sqrt(grip), so a faster pass jumps the corner straight to the speed carried
      -- (+1%) and the line is updated at the next point, not lap by lap
      local r = p.minV / target
      if r >= 0.97 then
        c.mult = math.min(1.50, c.mult * (1 + 0.003))
        c.last = 'at limit'
      else
        c.last = 'clean'
      end
    end
  end
  applyGM()
  if lineMsg then applyLines() end
  computeProfile()
  saveLearning()
  local moved = brakeShift(c) - before
  local msg = string.format('C%d %s', c.id, c.last)
  if timed then
    msg = msg .. string.format('  %.2f s', p.t)
    if c.lastDelta then msg = msg .. string.format(' (%+.2f vs best)', c.lastDelta) end
  end
  if math.abs(moved) >= 0.5 then
    msg = msg .. string.format('  | brake %.0f m %s', math.abs(moved), moved > 0 and 'later' or 'earlier')
  end
  setMsg(lineMsg or msg)
end

-- Other cars on track (not in the pits), counted at most twice a second. With soloOnly on, a pass with traffic
-- doesn't change the speed: traffic and slipstreams make it look faster than the car really is. The lateral line still learns.
function PAL.othersOnTrack()
  local now = os.clock()
  if PAL.trafficAt and now - PAL.trafficAt < 0.5 then return PAL.trafficN or 0 end
  PAL.trafficAt = now
  local okS, sim = pcall(ac.getSim)
  local cars = okS and sim and field(sim, 'carsCount') or 0
  if type(cars) ~= 'number' then cars = 0 end
  local n = 0
  for i = 1, cars - 1 do
    local okC, oc = pcall(ac.getCar, i)
    if okC and oc and field(oc, 'isConnected') ~= false and not (field(oc, 'isInPitlane') or field(oc, 'isInPit')) then
      n = n + 1
    end
  end
  PAL.trafficN = n
  return n
end

local function trackLearning(car)
  if #CORN == 0 then prevCi = ci return end
  -- finish line crossed: what was learned this lap is confirmed
  if prevCi and prevCi > N * 0.9 and ci < N * 0.1 and LRN.confirmAll() then
    applyGM()
    computeProfile()
    saveLearning()
    setMsg('Lap complete: learning confirmed')
  end
  if prevCi then
    local d = fwdSteps(prevCi, ci)
    if d > 40 and d < N - 5 then pass = nil end
    -- a sector split crossed: pending updates gain weight
    local spl = LRN.splits()
    if #spl > 0 and d > 0 and d < 20 then
      for _, s in ipairs(spl) do
        local ds = fwdSteps(prevCi, s)
        if ds >= 1 and ds <= d then
          if LRN.advance(pass and pass.c, LRN.sectorStep(#spl)) then
            applyGM()
            computeProfile()
          end
          break
        end
      end
    end
  end
  prevCi = ci

  local inPit = field(car, 'isInPitlane') or field(car, 'isInPit')
  local z = ZONE[ci]
  if pass and z ~= pass.c.id then
    local c = pass.c
    local off = fwdSteps(c.m, ci)
    if pass.valid and off > 0 and off <= c.zeOff + 20 then evaluatePass(pass) end
    pass = nil
  end
  if not pass and z and not inPit then
    local c = CORN[z]
    local back = fwdSteps(ci, c.m)
    pass = { c = c, valid = back >= c.zsOff - 15 and v > 8, minV = 1e9, off = false, spin = false,
      timing = false, t = 0, rec = {}, vrec = {}, maxDev = 0 }
  end
  if pass then
    -- a car on track during this pass (it can appear mid-corner): no speed learning from it, the lateral line still learns
    if S.soloOnly and PAL.othersOnTrack() > 0 then pass.traffic = true end
    -- speed at every point of the zone (for the braking factor), and the apex: the provisional update
    local ka = fwdSteps(pass.c.m, ci)
    if ka > N / 2 then ka = ka - N end
    pass.vrec[ka] = v
    if ka >= 0 and not pass.apex then
      pass.apex = true
      if pass.valid and not pass.traffic and not (pass.off or pass.spin) and pass.minV < 1e8 then
        local changed = LRN.provisional(pass.c, pass)
        local adv = #LRN.splits() == 0 and LRN.advance(pass.c)   -- no sectors: the next apexes are the checkpoints
        if changed or adv then
          applyGM()
          computeProfile()
          if changed then setMsg(string.format('C%d: line updated (provisional)', pass.c.id)) end
        end
      end
    end
    -- record where you are relative to the AI line (lateral offset, metres)
    local pos = field(car, 'position')
    if pos then
      local k = fwdSteps(pass.c.m, ci)
      if k > N / 2 then k = k - N end
      local lat = (pos.x - P[ci].x) * SAX[ci] + (pos.z - P[ci].z) * SAZ[ci]
      pass.rec[k] = lat
      if pass.timing and math.abs(lat) > pass.maxDev then pass.maxDev = math.abs(lat) end
    end
    -- corner timer: starts at a fixed gate so every pass measures the same stretch
    local paused = field(ac.getSim(), 'isPaused')
    if pass.timing then
      if not paused then pass.t = pass.t + frameDt end
    elseif pass.valid and fwdSteps(ci, pass.c.m) <= pass.c.zsOff - 16 then
      pass.timing = true
      pass.t = 0
    end
    if v < pass.minV then pass.minV = v pass.gear = field(car, 'gear') end   -- the gear at the slowest point, for carline.log
    local wo = field(car, 'wheelsOutside')
    if type(wo) == 'number' and wo >= 4 then pass.off = true end
    if v > 11 then
      local look, vel = field(car, 'look'), field(car, 'velocity')
      if look and vel then
        local ll = math.sqrt(look.x * look.x + look.z * look.z)
        local vl = math.sqrt(vel.x * vel.x + vel.z * vel.z)
        if ll > 1e-3 and vl > 1e-3 then
          local cosA = (look.x * vel.x + look.z * vel.z) / (ll * vl)
          if cosA < 0.82 then pass.spin = true end
        end
      end
    end
    if inPit then pass.valid = false end
  end
end

---------------------------------------------------------------------------
-- Track build
---------------------------------------------------------------------------

-- Horizontal curvature (Menger, ~8 m window), smoothed
local function curvature(pts, out)
  local w = math.max(2, math.floor(8 / STEP + 0.5))
  local raw = {}
  for i = 1, N do
    local a, b, c = pts[idx(i - w)], pts[i], pts[idx(i + w)]
    local abx, abz = b.x - a.x, b.z - a.z
    local acx, acz = c.x - a.x, c.z - a.z
    local bcx, bcz = c.x - b.x, c.z - b.z
    local cross = math.abs(abx * acz - abz * acx)
    local la = math.sqrt(abx * abx + abz * abz)
    local lb = math.sqrt(bcx * bcx + bcz * bcz)
    local lc = math.sqrt(acx * acx + acz * acz)
    local den = la * lb * lc
    raw[i] = den > 1e-6 and (2 * cross / den) or 0
  end
  for i = 1, N do
    local sum = 0
    for o = -w, w do sum = sum + raw[idx(i + o)] end
    out[i] = sum / (2 * w + 1)
  end
end

-- Builds the drawn line: AI line, replaced by your own line in corners where it won
applyLines = function()
  for i = 1, N do OFF[i] = 0 end
  for _, c in ipairs(CORN) do
    if c.useOwn and c.own then
      local n = #c.own
      for t = 1, n do
        local edge = math.min(t - 1, n - t)
        local w = math.min(1, edge / 15)          -- blend in/out over ~30 m
        OFF[idx(c.m + c.ownStart + t - 1)] = c.own[t] * w
      end
    end
  end
  local down = vec3(0, -1, 0)
  for i = 1, N do
    local o = OFF[i]
    if o ~= 0 then
      local p = P[i] + vec3(SAX[i] * o, 0, SAZ[i] * o)
      local ok, hit = pcall(physics.raycastTrack, p + vec3(0, 3, 0), down, 8)
      if ok and type(hit) == 'number' and hit >= 0 then p = p + vec3(0, 3 - hit, 0) end
      PE[i] = p
    else
      PE[i] = P[i]
    end
  end
  for i = 1, N do D[i] = math.max(0.1, (PE[idx(i + 1)] - PE[i]):length()) end
  curvature(PE, K)
  buildGeometry()
end

---------------------------------------------------------------------------
-- Track: the AI line, and the car-optimal line built from it
---------------------------------------------------------------------------

-- State shared with the rest of the app. line: car-optimal offsets from the AI line (nil = drawing the AI
-- line); stage: 'smooth' or 'refined'; hasSides: the track has edge data.
local opt = { line = nil, stage = nil, hasSides = false, co = nil, progress = 0, status = '', lapAI = 0, lapOpt = 0 }
local buildTrack, finishTrack, readSides, startOptimizer, stepOptimizer

-- The rest of this section is in a do ... end block (LuaJIT: at most 200 locals alive at once)
do

local PA = {}                    -- AI line points (fast_lane.ai)
local SAXA, SAZA = {}, {}        -- AI line sideways direction
local LO, HI = {}, {}            -- room for the line: sideways offsets from the AI line, inside the track edges
local baseKey = 'default'        -- car + track + layout

local function sampleTrack()
  local sim = ac.getSim()
  local len = sim.trackLengthM
  if not len or len < 100 then
    local prev = ac.trackProgressToWorldCoordinate(0)
    len = 0
    for k = 1, 2000 do
      local p = ac.trackProgressToWorldCoordinate(k / 2000)
      len = len + (p - prev):length()
      prev = p
    end
  end
  N = math.max(200, math.floor(len / STEP))

  local down = vec3(0, -1, 0)
  local spread = 0
  for i = 1, N do
    local p = ac.trackProgressToWorldCoordinate((i - 1) / N)
    local ok, hit = pcall(physics.raycastTrack, p + vec3(0, 3, 0), down, 8)
    if ok and type(hit) == 'number' and hit >= 0 then
      p = p + vec3(0, 3 - hit, 0)
    end
    PA[i] = p
    GM[i] = 1
    if i > 1 then spread = spread + (p - PA[i - 1]):length() end
  end
  if spread < 50 then
    error('This track has no AI line (fast_lane.ai). Try another track or layout.')
  end
  for i = 1, N do
    local b = PA[idx(i + 1)]
    local dx, dz = b.x - PA[i].x, b.z - PA[i].z
    local lh = math.max(1e-4, math.sqrt(dx * dx + dz * dz))
    SAXA[i], SAZA[i] = dz / lh, -dx / lh
  end
end

-- Surface probe (Diagnostics tab). Every 30 m of track, casts rays down across the track and writes the physics
-- surface at each sideways offset (key, grip/dirt, '!' = not valid track) plus the rain numbers to probe.log.
-- Drive the same stretch dry and wet and compare: it shows whether the surface data differs where puddles gather
-- (it may not: water is a global number).
function PAL.surfaceProbe(car)
  if v < 10 or not PA[ci] then return end
  if PAL.probeAt and fwdSteps(PAL.probeAt, ci) < 15 then return end
  PAL.probeAt = ci
  if PAL.probeLib == nil then
    local okL, lib = pcall(require, 'shared/sim/surfaces')
    PAL.probeLib = okL and lib or false
  end
  local lib = PAL.probeLib
  if not lib then return end
  local down = vec3(0, -1, 0)
  local base, sx, sz = PA[ci], SAXA[ci], SAZA[ci]
  local parts = {}
  for k = -8, 8 do
    local o = k * 1.5
    local okR, hit = pcall(lib.raycastDetailed, base + vec3(sx * o, 2, sz * o), down, 6, false, false, nil)
    local s = okR and hit and hit.surface
    parts[#parts + 1] = s and string.format('%+.1f %s %.2f/%.2f%s', o, tostring(s.key):sub(1, 12), s.grip or 0,
      s.dirtAdditive or 0, s.isValid and '' or '!') or string.format('%+.1f -', o)
  end
  local okS, sim = pcall(ac.getSim)
  local function f(k) local x = okS and sim and field(sim, k) return type(x) == 'number' and x or -1 end
  local lines = PAL.probeLines
  if not lines then lines = {} PAL.probeLines = lines end
  lines[#lines + 1] = string.format('%s #%d water %.2f wetness %.2f rain %.2f grip %.3f | %s', os.date('%H:%M:%S'), ci,
    f('rainWater'), f('rainWetness'), f('rainIntensity'), f('roadGrip'), table.concat(parts, ' | '))
  while #lines > 600 do table.remove(lines, 1) end
  local now = os.clock()
  if now - (PAL.probeSave or -99) > 10 then
    PAL.probeSave = now
    pcall(io.save, dataFolder() .. '/probe.log',
      'track ' .. tostring(baseKey) .. '  car ' .. tostring(carId) .. '\n' .. table.concat(lines, '\n') .. '\n')
  end
end

-- Wet edge test (Diagnostics). The game's surface data doesn't show puddles (see probe.log), so this measures
-- whether the car really slips more near the track edge on a wet road. Every frame on a wet (or dry, as the
-- control) road, in a corner (0.4 g or more, not braking), it adds the time, the worst tyre slip (ndSlip) and
-- the lateral g held, into a bin by distance between the tyres and the nearest track edge and by lateral g.
-- Comparing the same lateral g at different distances says if the edge is slippery. The file is named after
-- the "wet distance from the edges" setting, so runs at different settings don't overwrite each other.
PAL.EDGE_CUTS = { 0.25, 0.75, 1.5, 2.5 }
PAL.EDGE_NAMES = { '<0.25', '0.25-0.75', '0.75-1.5', '1.5-2.5', '>2.5' }
PAL.LOAD_CUTS = { 0.4, 0.8, 1.2 }
PAL.LOAD_NAMES = { '<0.4g', '0.4-0.8g', '0.8-1.2g', '>1.2g' }

function PAL.cutBin(x, cuts)
  local b = 1
  for i = 1, #cuts do if x >= cuts[i] then b = i + 1 end end
  return b
end

function PAL.edgeFlush(E)
  if not E or E.sec <= 0 then return end
  local rows = {}
  for _, b in pairs(E.bins) do rows[#rows + 1] = b end
  table.sort(rows, function(a, b)
    if a.cond ~= b.cond then return a.cond > b.cond end      -- wet first
    if a.lb ~= b.lb then return a.lb < b.lb end
    return a.cb < b.cb
  end)
  local out = {
    string.format('wet edge test  track %s  car %s  wet distance from the edges %.2f m (wetClear), edge %.2f m, wet tyre %s, grip used %s',
      tostring(baseKey), tostring(carId), E.setting, S.edge, tostring(model and model.info.wetTyre),
      model and model.info.gripUsed and string.format('%.3f', model.info.gripUsed) or 'n/a'),
    'clear = metres between the outer tyre and the nearest track edge. slip = share of the time the worst tyre had',
    'ndSlip above 1.2. nd = its average. vs model = lateral g held over the model prediction (1.00 = as predicted).',
    'Compare the same load band across clearances: if the edge is slippery, slip and nd go up as clear goes down.',
    '',
  }
  for _, b in ipairs(rows) do
    out[#out + 1] = string.format('%-3s load %-9s clear %-9s m  %6.1f s  slip %3.0f%%  nd %.2f  lat %.2f g  vs model %.2f',
      b.cond, PAL.LOAD_NAMES[b.lb], PAL.EDGE_NAMES[b.cb], b.t, 100 * b.slip / b.t, b.nd / b.t, b.lat / b.t, b.ratio / b.t)
  end
  out[#out + 1] = ''
  for _, l in ipairs(E.laps) do out[#out + 1] = l end
  pcall(io.save, dataFolder() .. '/wetedge_c' .. string.format('%03d', math.floor(E.setting * 100 + 0.5)) .. '_' .. E.start .. '.log',
    table.concat(out, '\n') .. '\n')
end

function PAL.edgeTelemetry(car, dt)
  if not (opt.hasSides and PAL.edgeP and PA[ci] and model) then return end
  if dt <= 0 or dt > 0.5 or field(ac.getSim(), 'isPaused') then return end
  local E = PAL.edgeT
  if E and E.setting ~= S.wetClear then PAL.edgeFlush(E) E = nil end     -- another setting: another file
  if not E then
    E = { setting = S.wetClear, start = os.date('%H%M%S'), bins = {}, laps = {}, lat = 0, sec = 0, wetSec = 0,
      lapSec = 0, lapSlip = 0, lapWater = 0, save = os.clock() }
    PAL.edgeT = E
  end
  local water = modelInputs and modelInputs.water or 0

  -- one line per lap
  local lc = field(car, 'lapCount')
  if type(lc) == 'number' then
    if E.lapCount and lc ~= E.lapCount then
      local ms = field(car, 'previousLapTimeMs')
      E.laps[#E.laps + 1] = string.format('lap %d  time %s  cornering %.0f s  slip %.0f%%  water %.2f', E.lapCount,
        type(ms) == 'number' and ms > 0 and string.format('%d:%06.3f', math.floor(ms / 60000), (ms % 60000) / 1000) or 'n/a',
        E.lapSec, E.lapSec > 0 and 100 * E.lapSlip / E.lapSec or 0, water)
      E.lapSec, E.lapSlip = 0, 0
    end
    E.lapCount = lc
  end

  local acc, pos = field(car, 'acceleration'), field(car, 'position')
  local wo = field(car, 'wheelsOutside')
  if not acc or not pos or v < 12 or (type(wo) == 'number' and wo > 0) then E.lat = 0 return end
  E.lat = E.lat + (math.abs(acc.x) * G - E.lat) * math.min(1, dt / 0.35)
  local cond = water >= 0.3 and 'wet' or (water < 0.05 and 'dry' or nil)
  if not cond or (field(car, 'brake') or 0) > 0.3 then return end
  local latG = E.lat / G
  if latG < PAL.LOAD_CUTS[1] then return end

  local o = (pos.x - PA[ci].x) * SAXA[ci] + (pos.z - PA[ci].z) * SAZA[ci]
  local clear = math.min(PAL.edgeP[ci] - o, PAL.edgeM[ci] + o) - (model.info.halfWidth or 1.0)
  local nd = 0
  local whs = car.wheels
  if whs then
    for i = 0, 3 do
      local x = whs[i] and whs[i].ndSlip
      if type(x) == 'number' and x > nd then nd = x end
    end
  end
  local pred = latAcc(v)
  local cb, lb = PAL.cutBin(clear, PAL.EDGE_CUTS), PAL.cutBin(latG, PAL.LOAD_CUTS)
  local key = cond .. cb .. lb
  local b = E.bins[key]
  if not b then b = { cond = cond, cb = cb, lb = lb, t = 0, nd = 0, slip = 0, lat = 0, ratio = 0 } E.bins[key] = b end
  local slipping = nd > 1.2 and dt or 0
  b.t, b.nd, b.slip = b.t + dt, b.nd + nd * dt, b.slip + slipping
  b.lat, b.ratio = b.lat + latG * dt, b.ratio + (pred > 1 and E.lat / pred or 0) * dt
  E.sec = E.sec + dt
  if cond == 'wet' then E.wetSec = E.wetSec + dt end
  E.lapSec, E.lapSlip, E.lapWater = E.lapSec + dt, E.lapSlip + slipping, water
  local now = os.clock()
  if now - E.save > 10 then E.save = now PAL.edgeFlush(E) end
end

-- Track edges. CSP gives the room to the left and right of the AI line; which of those is our "+sideways"
-- direction is found from the corners: at an apex the AI line runs close to the inside edge.
-- Water on the road in steps of 0.25 (with some hysteresis so it doesn't flap on a boundary), and the file key
-- for the line computed with it. The edges are slippery when wet (measured: within ~0.75 m of the edge the
-- tyres slip 2-3 times more, see NOTAS.md), so the wetter it is the more the line keeps away from them: the
-- distance between the tyres and the edge goes from `edge` (dry) to `wetClear` (fully wet), never below `edge`.
function PAL.wetStep()
  local x = math.min(1, math.max(0, modelInputs and modelInputs.water or 0)) * 4
  if PAL.wetCur and math.abs(x - PAL.wetCur[1]) < 0.7 then return PAL.wetCur[1] end
  return math.floor(x + 0.5)
end
function PAL.wetClearAt(step)
  return S.edge + math.max(0, S.wetClear - S.edge) * step / 4
end
-- The key holds the distance itself (in 5 cm), so a change of `wetClear` or `edge` finds or builds its own line,
-- and with wetClear at or below edge a wet road keeps the dry line.
function PAL.wetKey(step)
  if step <= 0 or PAL.wetClearAt(step) <= S.edge + 1e-6 then return '' end
  return string.format('_c%d', math.floor(PAL.wetClearAt(step) * 20 + 0.5))
end

function readSides()
  local wetStep = PAL.wetStep()
  PAL.wetCur = { wetStep, PAL.wetKey(wetStep) }
  local raw, sumW = {}, {}
  for i = 1, N do
    local ok, s = pcall(ac.getTrackAISplineSides, (i - 1) / N)
    local l, r = 0, 0
    if ok and s then l, r = s.x or 0, s.y or 0 end
    raw[i] = { l, r }
    sumW[i] = l + r
  end
  table.sort(sumW)
  opt.hasSides = sumW[math.floor(N / 2)] >= 4
  if not opt.hasSides then 
    Log.write('info', 'track ' .. baseKey .. ': no edge data, using the AI line')
    return
  end

  local votes = 0
  for i = 1, N do
    local a, b, c = PA[idx(i - 4)], PA[i], PA[idx(i + 4)]
    local d1x, d1z, d2x, d2z = b.x - a.x, b.z - a.z, c.x - b.x, c.z - b.z
    local turn = (d2x - d1x) * SAXA[i] + (d2z - d1z) * SAZA[i]   -- > 0: corner turns towards +sideways
    if math.abs(turn) > 0.25 then
      local l, r = raw[i][1], raw[i][2]
      if math.abs(l - r) > 1 then
        local insideIsLeft = l < r
        votes = votes + ((turn > 0) == insideIsLeft and 1 or -1)
      end
    end
  end
  local leftIsPlus = votes >= 0
  Log.write('info', string.format('track %s: %d points, edges found, left edge on the %s side (votes %d)',
    baseKey, N, leftIsPlus and '+' or '-', votes))

  local half = (model and model.info.halfWidth or 1.0) + PAL.wetClearAt(wetStep)   -- centre to outer tyre edge + room
  PAL.edgeP, PAL.edgeM = {}, {}       -- room from the AI line to each edge, for the wet edge test
  for i = 1, N do
    local l = math.min(15, math.max(0, raw[i][1]))
    local r = math.min(15, math.max(0, raw[i][2]))
    local plus, minus = leftIsPlus and l or r, leftIsPlus and r or l
    PAL.edgeP[i], PAL.edgeM[i] = plus, minus
    local lo, hi = -(minus - half), plus - half
    if lo > hi then lo, hi = (lo + hi) / 2, (lo + hi) / 2 end
    LO[i], HI[i] = lo, hi
  end
end

-- Builds the line from the AI line plus sideways offsets (nil = the AI line itself) and everything that depends on it
function finishTrack(offsets)
  local down = vec3(0, -1, 0)
  for i = 1, N do
    local o = offsets and offsets[i] or 0
    if o ~= 0 then
      local p = PA[i] + vec3(SAXA[i] * o, 0, SAZA[i] * o)
      local ok, hit = pcall(physics.raycastTrack, p + vec3(0, 3, 0), down, 8)
      if ok and type(hit) == 'number' and hit >= 0 then p = p + vec3(0, 3 - hit, 0) end
      P[i] = p
    else
      P[i] = PA[i]
    end
  end
  pass = nil

  for i = 1, N do
    local b = P[idx(i + 1)]
    DA[i] = math.max(0.1, (b - P[i]):length())
    D[i] = DA[i]
    PE[i] = P[i]
    OFF[i] = 0
    local dx, dz = b.x - P[i].x, b.z - P[i].z
    local lh = math.max(1e-4, math.sqrt(dx * dx + dz * dz))
    SAX[i], SAZ[i] = dz / lh, -dx / lh
  end

  -- Map: rotate the track so its longest axis is horizontal (fits the window better)
  local mx, mz = 0, 0
  for i = 1, N do mx = mx + P[i].x mz = mz + P[i].z end
  mx, mz = mx / N, mz / N
  local sxx, szz, sxz = 0, 0, 0
  for i = 1, N do
    local dx, dz = P[i].x - mx, P[i].z - mz
    sxx, szz, sxz = sxx + dx * dx, szz + dz * dz, sxz + dx * dz
  end
  local atan2 = math.atan2 or math.atan
  local th = 0.5 * atan2(2 * sxz, sxx - szz)
  local cs, sn = math.cos(-th), math.sin(-th)
  mapMinX, mapMaxX, mapMinZ, mapMaxZ = 1e9, -1e9, 1e9, -1e9
  for i = 1, N do
    local dx, dz = P[i].x - mx, P[i].z - mz
    local rx, rz = dx * cs - dz * sn, dx * sn + dz * cs
    MX[i], MZ[i] = rx, rz
    if rx < mapMinX then mapMinX = rx end
    if rx > mapMaxX then mapMaxX = rx end
    if rz < mapMinZ then mapMinZ = rz end
    if rz > mapMaxZ then mapMaxZ = rz end
  end
  mapLayout = nil

  curvature(P, KA)
  for i = 1, N do K[i] = KA[i] end

  buildGeometry()
  computeProfile()
  profileBase()
  buildCorners()
  buildPalette()

  -- learning on the optimal line is kept apart from learning on the AI line
  saveKey = baseKey .. (offsets and '_opt' or '')
  loadLearning()
end

---------------------------------------------------------------------------
-- Car-optimal line (lineopt.lua). Plug and play: the least-curvature line is computed when the track
-- loads (fast), so a good line is there from the first metre; the fastest line for the car is then
-- refined on another CPU core (lineworker.lua) and replaces it when ready. Both are saved per car + track.
---------------------------------------------------------------------------

local OPT_BUDGET = 0.004       -- main-thread fallback (no background workers): seconds per frame
local function linePath() return dataFolder() .. '/line_' .. baseKey .. ((PAL.wetCur and PAL.wetCur[2]) or '') .. '.txt' end

local function saveLine(n, stage)
  local t = {}
  for i = 1, N do t[i] = string.format('%.2f', n[i]) end
  writeFile(linePath(), 'N;' .. N .. ';' .. stage .. '\n' .. table.concat(t, ','))
end

local function loadLine()
  local text = readFile(linePath())
  if not text then return nil end
  local head, stage, body = text:match('^N;(%d+);?(%a*)%s*\n(.*)$')
  if tonumber(head) ~= N then return nil end
  local n = {}
  for num in body:gmatch('[^,%s]+') do n[#n + 1] = tonumber(num) or 0 end
  if #n ~= N then return nil end
  return n, stage ~= '' and stage or 'refined'
end

-- Track and car limits for lineopt (plain tables, so they can go to a background worker)
local function optimizerInput(start)
  local px, pz, sx, sz, lo, hi = {}, {}, {}, {}, {}, {}
  for i = 1, N do
    px[i], pz[i], sx[i], sz[i], lo[i], hi[i] = PA[i].x, PA[i].z, SAXA[i], SAZA[i], LO[i], HI[i]
  end
  local lat, brk, acc = {}, {}, {}
  for i = 0, math.floor(VCAP) + 1 do
    lat[i + 1], brk[i + 1], acc[i + 1] = latAcc(i), brakeAcc(i), accelAt(i)
  end
  return { N = N, step = STEP, px = px, pz = pz, sx = sx, sz = sz, lo = lo, hi = hi,
    lat = lat, brk = brk, acc = acc, tableStep = 1, vcap = VCAP, start = start }
end

local function useLine(n, stage)
  opt.line, opt.stage = n, stage
  saveLine(n, stage)
  if S.optimal then finishTrack(n) end
end

local function refineDone(n, lapStart, lapOpt, cps)
  opt.running, opt.co = false, nil
  opt.lapOpt, opt.cps = lapOpt, cps
  opt.status = 'done'
  useLine(n, 'refined')
  Log.write('info', string.format('line tuned (%s) in %.1f s: lap %.3f s, %d control points',
    tostring(opt.mode), os.clock() - (opt.t0 or os.clock()), lapOpt, cps or 0))
  setMsg(string.format('Line tuned for this car: %.2f s faster than the AI line', opt.lapAI - lapOpt))
end

-- Fallback: refine in the main thread, a few ms per frame
local function refineInMainThread(input)
  opt.mode = 'main thread'
  opt.co = coroutine.create(function()
    local start = os.clock()
    return { LineOpt.run(input, 'refine', input.start, function(p, s)
      opt.progress, opt.status = p, s
      if os.clock() - start > (_G.__carlineBudget or OPT_BUDGET) then
        coroutine.yield()
        start = os.clock()
      end
    end) }
  end)
end

local function startRefine(from)
  local input = optimizerInput(from)
  opt.running, opt.progress, opt.status, opt.t0 = true, 0, 'starting', os.clock()
  opt.run = (opt.run or 0) + 1
  local run = opt.run
  if ac.startBackgroundWorker and not _G.__carlineNoWorker then
    local ok = pcall(ac.startBackgroundWorker, 'lineworker', input, function(err, data)
      if run ~= opt.run then return end
      if err or type(data) ~= "table" or type(data.n) ~= "table" or #data.n ~= N then
        Log.write('error', 'background worker failed, tuning in the main thread instead: ' .. tostring(err))
        refineInMainThread(input)
      else
        refineDone(data.n, data.lapStart, data.lapOpt, data.cps)
      end
    end)
    if ok then
      opt.mode = 'background'
      return
    end
  end
  refineInMainThread(input)
end

-- First usable line right away, then the tuned one in the background
function startOptimizer(fromScratch)
  if not opt.hasSides then
    opt.status = 'this track has no edge data'
    return
  end
  if fromScratch or not opt.line then
    local t0 = os.clock()
    local n, lapAI, lapSmooth = LineOpt.run(optimizerInput(nil), 'smooth')
    opt.smoothMs = (os.clock() - t0) * 1000
    opt.lapAI, opt.lapOpt = lapAI, lapSmooth
    Log.write('info', string.format('smooth line in %.1f ms: lap %.3f s (AI line %.3f s)', opt.smoothMs, lapSmooth, lapAI))
    useLine(n, 'smooth')
  end
  startRefine(opt.line)
end

-- Called every frame (main-thread fallback only; the worker calls back by itself)
function stepOptimizer()
  if not opt.co then return end
  local ok, res = coroutine.resume(opt.co)
  if not ok then
    opt.co, opt.running, opt.status = nil, false, 'error: ' .. tostring(res)
    return
  end
  if coroutine.status(opt.co) == 'dead' and type(res) == 'table' then
    refineDone(res[1], res[2], res[3], res[4])
  end
end

pcall(ac.onSharedEvent, 'CarLine.lineProgress', function(data)
  if type(data) == 'table' and opt.running then opt.progress, opt.status = data.p or 0, data.s or '' end
end)

function buildTrack()
  sampleTrack()

  pcall(function() carId = ac.getCarID(0) end)
  loadCalibration()
  rebuildModel(ac.getCar(0), true)

  local trackId, layout = 'track', ''
  pcall(function() trackId = ac.getTrackID() end)
  pcall(function() layout = ac.getTrackLayout() or '' end)
  baseKey = sanitize(carId) .. '__' .. sanitize(trackId) .. (layout ~= '' and ('_' .. sanitize(layout)) or '')

  readSides()
  opt.line, opt.stage = loadLine()
  finishTrack(S.optimal and opt.line or nil)
  if S.optimal and (not opt.line or opt.stage ~= 'refined') then
    startOptimizer()       -- no line yet: smooth one now; or tuning was cut short last time: carry on
  elseif opt.line then
    opt.status = 'loaded'
  end
end

end

local function colorIndex(ratio)
  local t = (ratio - 0.90) / 0.15
  if t < 0 then t = 0 elseif t > 1 then t = 1 end
  return math.floor(t * PAL_STEPS + 0.5)
end

-- The water level changed by a step (or the wet edge setting did): the room from the edges changes, so the line is
-- loaded or computed again for it. At most once every 20 s.
function PAL.rewet()
  if not ready or not S.optimal or not PAL.wetCur then return end
  local now = os.clock()
  local step = PAL.wetStep()
  if PAL.wetKey(step) == PAL.wetCur[2] or now - (PAL.wetAt or -99) < 20 then return end
  PAL.wetAt = now
  Log.write('info', string.format('water level changed: line for step %d of 4 (%.2f m between the tyres and the edges)', step, PAL.wetClearAt(step)))
  opt.run, opt.running, opt.co = (opt.run or 0) + 1, false, nil      -- drop any tuning in progress: it was for the old limits
  readSides()
  opt.line, opt.stage = loadLine()
  finishTrack(opt.line)
  if not opt.line or opt.stage ~= 'refined' then startOptimizer() else opt.status = 'loaded' end
end

-- Live wet grip: the water reported by the game is one global number, so on top of the predicted loss the
-- car itself is watched. If a tyre is well past its grip peak (or the car points away from where it goes)
-- for a moment on a wet road, the live grip multiplier drops 5% (once per slide, down to 0.6), the
-- model is rebuilt with it and the line gets more cautious; it recovers slowly (5% in 5 s) while the car
-- grips, and goes above 1 (up to 1.3) when the car holds more lateral g than predicted without sliding.
-- Does nothing on a dry road. Also holds "SLIP" in the HUD for a moment.
function PAL.trackSlip(car, dt)
  local water = modelInputs and modelInputs.water or 0
  local live = PAL.live or 1
  if water < 0.02 or v < 15 then
    PAL.slipT = 0
    PAL.live = live < 1 and math.min(1, live + 0.01 * dt) or math.max(1, live - 0.003 * dt)
    return
  end
  local nd = 0
  local whs = car.wheels
  if whs then
    for i = 0, 3 do
      local w = whs[i]
      local x = w and w.ndSlip
      if type(x) == 'number' and x > nd then nd = x end
    end
  end
  local sliding = nd > 1.5
  local look, vel = field(car, 'look'), field(car, 'velocity')
  if look and vel then
    local ll = math.sqrt(look.x * look.x + look.z * look.z)
    local vl = math.sqrt(vel.x * vel.x + vel.z * vel.z)
    if ll > 1e-3 and vl > 1e-3 and (look.x * vel.x + look.z * vel.z) / (ll * vl) < 0.9 then sliding = true end
  end
  local now = os.clock()
  if sliding then
    PAL.slipT = (PAL.slipT or 0) + dt
    if PAL.slipT > 0.15 then
      PAL.slipUntil = now + 1.5
      -- one drop per slide: a spin keeps the slip high for seconds and that isn't new information
      if PAL.slipArmed ~= false then
        PAL.slipArmed = false
        PAL.live = math.max(0.6, (PAL.live or 1) - 0.05)
        Log.write('info', string.format('slip on a wet road at %.0f km/h (tyre slip %.2f): live grip x%.2f [%.0f]',
          v * 3.6, nd, PAL.live, now))
      end
    end
  else
    PAL.slipT = 0
    PAL.slipFree = (PAL.slipFree or 0) + dt
    if PAL.slipFree > 1.0 then PAL.slipArmed = true end   -- gripping again for a second: next slide counts
    local pred = latAcc(v)
    local ratio = pred > 1 and latF / pred or 0
    if ratio > 1.02 and nd < 1.2 then
      -- the car holds more lateral g than the model predicts and isn't sliding: it really can go that fast.
      -- The reward weighs more than a slide takes off: up to +10% per second against -5% per slide.
      PAL.live = math.min(1.3, live + math.min(0.10, (ratio - 1) * 0.8) * dt)
      local q = math.floor(PAL.live * 20 + 0.5) / 20
      if q > (PAL.liveLogged or 1) then
        PAL.liveLogged = q
        Log.write('info', string.format('grip bonus on a wet road at %.0f km/h (%.2f g held, %.2f g predicted): live grip x%.2f',
          v * 3.6, latF / G, pred / G, q))
      end
    elseif live < 1 then
      PAL.live = math.min(1, live + 0.01 * dt)
    elseif live > 1 then
      PAL.live = math.max(1, live - 0.003 * dt)
      PAL.liveLogged = math.min(PAL.liveLogged or 1, math.floor(PAL.live * 20 + 0.5) / 20)
    end
  end
  if sliding then PAL.slipFree = 0 end
end

local function update(dt)
  if not built then
    built = true
    local ok = Log.guard('loading the track', buildTrack)
    if ok then ready = true else err = Log.lastError or 'could not load the track' end
  end
  if not ready then return end

  -- conditions sample into carline.log every 5 s (only when something changed), to see what the game reports
  local nowC = os.clock()
  if nowC - (Log.condT or -100) > 5 then
    Log.condT = nowC
    pcall(function()
      local sim = ac.getSim()
      local function f(k, d) local x = sim[k] return type(x) == 'number' and string.format(d, x) or 'n/a' end
      Log.write('conditions', string.format('grip %s wetness %s water %s rain %s | model grip %s | sky %s night %.0f%% now %.1f | time %s',
        f('roadGrip', '%.3f'), f('rainWetness', '%.2f'), f('rainWater', '%.2f'), f('rainIntensity', '%.2f'),
        model and model.info.gripUsed and string.format('%.3f', model.info.gripUsed) or 'none',
        PAL.sky and string.format('%.4f', PAL.sky) or 'n/a', (PAL.night or 0) * 100, PAL.m or 0,
        type(sim.timeTotalSeconds) == 'number' and string.format('%02d:%02d', math.floor(sim.timeTotalSeconds / 3600) % 24,
          math.floor(sim.timeTotalSeconds / 60) % 60) or 'n/a'))
    end)
  end

  local car = ac.getCar(0)
  if not car then return end
  local sp = car.splinePosition or 0
  PAL.spf = sp * N + 1                       -- same, as a fractional point index
  ci = idx(math.floor(sp * N) + 1)
  v = (car.speedKmh or 0) / 3.6

  Log.guard('car data', function()
    -- learn the car's real acceleration at full throttle
    local gas, brk = field(car, 'gas') or 0, field(car, 'brake') or 0
    if vPrevAcc and frameDt > 0.001 then
      local a = (v - vPrevAcc) / frameDt
      if a > 25 or a < -60 then a = 0 accSmooth = 0 end   -- resets / teleports: ignore
      accSmooth = accSmooth + (a - accSmooth) * 0.15
      if gas > 0.95 and brk < 0.05 and v > 5 then
        local b = math.floor(v * 3.6 / 10)
        local cur = ACCL[b] or 0
        -- moves both ways, so one lucky run (slipstream, a downhill) can't stick for good. And never more than
        -- 15% over what the car's own data says, so a bad run can't push it far off.
        local nxt = cur + (accSmooth - cur) * 0.05
        if usingCar() then nxt = math.min(nxt, model.accel(v) * 1.15) end
        ACCL[b] = nxt
      end
    end
    vPrevAcc = v
    if v > vTopSeen then vTopSeen = v end
    trackCalibration(car, frameDt)
    pcall(PAL.trackSlip, car, frameDt)
    pcall(PAL.rewet)
    if S.probe then pcall(PAL.surfaceProbe, car) end
    if S.edgeLog then pcall(PAL.edgeTelemetry, car, frameDt) end
    local now = os.clock()
    if now - modelCheckTime > 1 then
      modelCheckTime = now
      local changed = rebuildModel(car)
      if now - calCheckTime > 3 then
        calCheckTime = now
        if applyCalibration() then changed = true end
      end
      if changed then recomputeAll() end
    end
    -- your best lap (from the game)
    local bl = field(car, 'bestLapTimeMs')
    if type(bl) == 'number' and bl > 10000 and (bestLapMs <= 0 or bl < bestLapMs) then
      bestLapMs = bl
      computeProfile()
      saveLearning()
    end
  end)
  if not Log.guard('learning', trackLearning, car) then pass = nil end
  if not Log.guard('line tuning', stepOptimizer) then opt.co, opt.running, opt.status = nil, false, 'error (see log)' end

  local dist = 0
  brakeIn = nil
  local maxSteps = math.floor(math.max(S.ahead, 600) / STEP)
  for o = 0, maxSteps do
    local j = idx(ci + o)
    if v > VP[j] then brakeIn = dist break end
    dist = dist + D[j]
  end

  local minV, minD, dd = 1e9, 0, 0
  for o = 1, math.floor(800 / STEP) do
    local j = idx(ci + o)
    dd = dd + D[j]
    if VT[j] < minV then minV, minD = VT[j], dd end
  end
  if minV < 250 / 3.6 then
    nextCornerKmh, nextCornerDist = minV * 3.6, minD
  else
    nextCornerKmh, nextCornerDist = nil, nil
  end

  -- one word per colour of the line just ahead of the car: CLEAR (green), READY (yellow to orange: a
  -- braking zone is coming), BRAKE (red: brake, as late as possible once you are on it)
  local ka = PAL.kAhead
  if ka then
    if ka >= math.floor(0.85 * PAL_STEPS) then
      hudText, hudColor = PAL.capAhead and 'SLOW DOWN' or 'BRAKE', C.red
    elseif ka > math.floor(0.38 * PAL_STEPS) then
      hudText = PAL.capAhead and 'SLOW DOWN' or 'READY'
      hudColor = ka >= math.floor(0.55 * PAL_STEPS) and C.orange or C.yellow
    else
      hudText, hudColor = 'CLEAR', C.green
    end
  elseif brakeIn == nil or brakeIn >= 200 then
    hudText, hudColor = 'CLEAR', C.green
  elseif brakeIn < 3 then
    hudText, hudColor = 'BRAKE', C.red
  elseif brakeIn < 60 then
    hudText, hudColor = 'READY', C.orange
  else
    hudText, hudColor = 'READY', C.yellow
  end
  if os.clock() < (PAL.slipUntil or 0) then hudText, hudColor = 'SLIP', C.red end
end

-- Sections from here on are wrapped in do ... end: LuaJIT allows at most 200 local variables at the top
-- level of a file, and these are only used by the global callbacks defined inside them.
do

-- Ctrl+Shift+D toggles the line
local hotWas = false
local function keyDown(k)
  local ok, r = pcall(ac.isKeyDown, k)
  return ok and r
end
local function hotkey()
  local KI = ui and ui.KeyIndex
  if not KI or not KI.Control or not KI.Shift or not KI.D then return end
  local now = keyDown(KI.Control) and keyDown(KI.Shift) and keyDown(KI.D)
  if now and not hotWas then
    S.show = not S.show
    setMsg(S.show and 'Line on' or 'Line off')
  end
  hotWas = now and true or false
end

-- The game's own ideal line draws over ours. Its command is IDEAL_LINE: the one the key binding in
-- cfg\controls.ini [IDEAL_LINE] runs (I by default). Sent at most once every 2 s, 3 times per time it shows;
-- if that doesn't turn it off the window tells you to press the key yourself. The log says what happened.
local IDEAL_CMD = 'IDEAL_LINE'
local idealTries, idealAt = 0, -10
local function idealOff()
  if not S.hideGameLine then PAL.idealOn = false return end
  local okU, ui0 = pcall(ac.getUI)
  local shown = okU and ui0 and ui0.idealLineShown
  PAL.idealOn = shown and true or false
  if not shown then idealTries = 0 return end
  local now = os.clock()
  if now - idealAt < 2 or idealTries >= 3 then return end
  idealAt = now
  idealTries = idealTries + 1
  local okC, res = pcall(ac.trySimKeyPressCommand, IDEAL_CMD)
  Log.write('info', string.format("game ideal line is on: sent '%s' -> %s", IDEAL_CMD, tostring(okC and res)))
end

function script.update(dt)
  frameDt = dt or 0.016
  Log.guard('update', update, dt)
  pcall(hotkey)
  pcall(idealOff)
end

end

---------------------------------------------------------------------------
-- 3D drawing
---------------------------------------------------------------------------

do

-- s sideways and f forward (metres) from point j. ca/sa tilt the shape up around its rear edge:
-- ca shortens it forward, sa is the height per metre of length (so standing height is its own setting).
local function place(q, j, s, f, ca, sa)
  local fc = f * ca
  q.x = BX[j] + SX[j] * s + FX[j] * fc
  q.y = BY[j] + FY[j] * fc + math.max(0, f) * sa
  q.z = BZ[j] + SZ[j] * s + FZ[j] * fc
end

-- Same as place, but with a plain height above the line point (h) and no tilt
local function placeAt(q, j, s, f, h)
  q.x = BX[j] + SX[j] * s + FX[j] * f
  q.y = BY[j] + FY[j] * f + h
  q.z = BZ[j] + SZ[j] * s + FZ[j] * f
end

local function drawShape(j, shape, ca, sa, col)
  for qi = 1, #shape do
    local q = shape[qi]
    place(Q1, j, q[1], q[2], ca, sa)
    place(Q2, j, q[3], q[4], ca, sa)
    place(Q3, j, q[5], q[6], ca, sa)
    place(Q4, j, q[7], q[8], ca, sa)
    render.quad(Q1, Q2, Q3, Q4, col, nil, true)
  end
end

-- h0 / h1: height of the start and the end of the strip (the line style rises in the red, like a wave)
local function drawLine(j, halfW, len, col, h0, h1)
  place(Q1, j, -halfW, 0, 1, 0)
  place(Q2, j, halfW, 0, 1, 0)
  place(Q3, j, halfW, len, 1, 0)
  place(Q4, j, -halfW, len, 1, 0)
  if h0 then Q1.y = Q1.y + h0 Q2.y = Q2.y + h0 end
  if h1 then Q3.y = Q3.y + h1 Q4.y = Q4.y + h1 end
  render.quad(Q1, Q2, Q3, Q4, col, nil, true)
end

-- Day brightness at noon, night brightness once the sky is black, and a continuous blend in between so the
-- line keeps its strength through dusk and dawn. The darkness is measured from the sky colour the game is
-- really rendering (the sun angle and the clock can disagree with it, e.g. with Pure), relative to the
-- brightest sky seen (0.2186 at noon on Nordschleife, raised if a brighter one shows up): factor 0 from 50%
-- of that, 1 at 6% or less (already dark: 0.0083 of 0.2186 looked too weak at half the night brightness),
-- linear in between on a log scale. Without a sky colour, the sun angle.
local function updateNight()
  local n
  if S.nightPreview then
    n = 1
  else
    local okS, sim = pcall(ac.getSim)
    local sky = okS and sim and sim.skyColor
    if sky then
      local lum = 0.2126 * sky.r + 0.7152 * sky.g + 0.0722 * sky.b
      PAL.sky = lum
      PAL.skyMax = math.max(PAL.skyMax or 0.2186, lum)
      local l = math.log10(math.max(lum / PAL.skyMax, 1e-5))
      n = math.min(1, math.max(0, (-0.3 - l) / 0.92))
    else
      local ok, deg = pcall(ac.getSunPitchAngle)
      if not ok or type(deg) ~= 'number' then return end
      n = math.min(1, math.max(0, (6 - deg) / 12))
    end
  end
  if math.abs(n - (PAL.night or 0)) > 0.02 then
    PAL.night = n
    buildPalette()
  end
end

-- Speed at the slowest point of the corner that starts at point j: runs forward along the line until the
-- profile climbs back up
function PAL.apexSpeed(j)
  local mn = VP[j]
  for k = 1, 300 do
    local x = VP[idx(j + k)]
    if x < mn then mn = x elseif x > mn * 1.25 then break end
  end
  return mn
end

-- The gear to be in for a corner whose slowest point is at speed v (nil if the car's data has no gears)
function PAL.gearFor(v, prev)
  if not (usingCar() and model.gearFor) then return nil end
  local ok, g = pcall(model.gearFor, v, prev)
  return ok and g or nil
end

-- One brake marker at track position p (a fractional point index): a disc standing upright, perpendicular to
-- the line (its normal is the line's level direction, not toward the car), sitting on the road with its bottom at the
-- "up" setting; the side / forward settings place it against the line. alpha is its opacity: it fades as less
-- braking is needed. gear, if given, is written in its centre: the gear to drop to for the corner.
local function drawMark(p, alpha, gear)
  local j0 = math.floor(p)
  local j = idx(j0)
  local r = S.markW / 2
  placeAt(Q1, j, S.markX, (p - j0) * D[j] + S.markF, S.markY + r)
  local dir, c, m = PAL.dir, PAL.markC, PAL.mark
  if not dir then dir = vec3(0, 0, 1) PAL.dir = dir end
  if not c then c = rgbm(m.r, m.g, m.b, 1) PAL.markC = c end
  local hl = math.max(1e-4, math.sqrt(FX[j] * FX[j] + FZ[j] * FZ[j]))
  dir.x, dir.y, dir.z = FX[j] / hl, 0, FZ[j] / hl   -- level: a hill doesn't tilt it
  c.r, c.g, c.b, c.mult = m.r, m.g, m.b, alpha
  render.circle(Q1, dir, r, c, nil, true)
  if gear and S.markGear then
    local t = PAL.txtC
    if not t then t = rgbm(1, 1, 1, 1) PAL.txtC = t end
    t.mult = alpha                       -- fades with the circle
    render.debugText(Q1, tostring(gear), t, math.max(0.5, r * 1.6 * S.markGearSize))
  end
end

local function drawLine3D()
  updateNight()
  render.setBlendMode(render.BlendMode.AlphaBlend)
  render.setCullMode(render.CullMode.None)
  render.setDepthMode(render.DepthMode.ReadOnlyLessEqual)
  local fromO = -math.floor(S.behind / STEP)
  local toO = math.floor(S.ahead / STEP)
  local ease = 1 - math.exp(-frameDt * S.fallSpeed)   -- same smoothing at any frame rate
  local style = math.floor(S.style + 0.5)
  local shape = SHAPES[style]
  local useTilt = S.domino and shape ~= nil
  -- height per metre of length when fully standing, so it reaches the style's standing height
  local standPerM = shape and (SHAPE_STAND[style] or 0) / math.max(0.05, SHAPE_LEN[style] or 1) or 0
  -- chevrons are spaced out; fixed track points so they don't crawl along the line
  local every = style == 4 and math.max(1, math.floor(S.gap / STEP + 0.5)) or 1

  -- Colours, from far to near. Past the brake point (your speed above the line's) it goes orange to red.
  -- Before it, a warning stretch fades yellow to orange. Its length is a share of the braking zone ahead
  -- (from your speed down to that corner's speed): a hard stop gets a long warning, a lift gets a short one.
  local greenMax = math.floor(0.38 * PAL_STEPS)
  local capV = usingCar() and model and model.vWetCap or nil
  local decel = math.max(1, S.brakeSafety * brakeAcc(v))
  local distToRed, warnDist, runMin, prevRed = 1e9, 0, nil, false
  -- KCP marks the points whose colour comes from the wet top speed of the straights (not from a braking
  -- zone): they get the colours but stay flat, and the HUD says SLOW. Only a real braking zone stands up.
  local KCP = PAL.kcp
  if not KCP then KCP = {} PAL.kcp = KCP end
  local capRun = false
  -- brake points ahead: the first red point on the way in (nearest end of each red stretch)
  local BP = PAL.bp
  if not BP then BP = {} PAL.bp = BP end
  local BPD = PAL.bpd          -- distance each one needs to brake from your speed (sets its size)
  if not BPD then BPD = {} PAL.bpd = BPD end
  local BPV = PAL.bpv          -- speed at the corner each one leads to (for the gear)
  if not BPV then BPV = {} PAL.bpv = BPV end
  local nbp = 0
  for o = toO, fromO, -1 do
    local j = idx(ci + o)
    local r = v / VP[j]
    local k
    local flat = false
    if r >= 1 then
      local cp = capV ~= nil and VP[j] >= capV * 0.999
      capRun = (not prevRed and cp) or (prevRed and capRun and cp)
      flat = cp
      runMin = (prevRed and runMin) and math.min(runMin, VP[j]) or VP[j]
      prevRed = true
      distToRed = 0
      k = colorIndex(r)
    else
      if prevRed then
        -- yellow to orange before the red (the brake point): yellow warns, orange is nearly there. A share of
        -- the braking distance (a hard stop warns early) plus a lead time at your speed (a small lift still
        -- gets a warning you can use), longer when the road is wet.
        local brakeD = (v * v - runMin * runMin) / (2 * decel)
        local wet = 1 + 0.5 * ((modelInputs and modelInputs.water) or 0)
        warnDist = math.max(5, (brakeD * S.warnShare / 100 + v * 0.8) * wet)
        prevRed = false
        if o + 1 >= 0 and not capRun then nbp = nbp + 1 BP[nbp] = idx(ci + o + 1) BPD[nbp] = brakeD BPV[nbp] = PAL.apexSpeed(BP[nbp]) end
      end
      distToRed = distToRed + D[j]
      if distToRed < warnDist then
        k = math.floor((0.40 + 0.30 * (1 - distToRed / warnDist)) * PAL_STEPS + 0.5)
        flat = capRun
      else
        k = math.min(colorIndex(r), greenMax)
      end
      -- close to the wet top speed of the straights: yellow to orange as you get near it
      if capV and VP[j] >= capV * 0.999 and r > 0.8 then
        local kc = math.floor((0.40 + 0.45 * math.min(1, (r - 0.8) / 0.2)) * PAL_STEPS + 0.5)
        if kc > k then k, flat = kc, true end
      end
    end
    KC[o - fromO + 1] = k
    KCP[o - fromO + 1] = flat
  end

  local win = math.min(toO, math.max(1, math.ceil((10 + 0.25 * v) / STEP)))
  local kmax, capAhead = 0, false
  for o = 0, win do
    local kk = KC[o - fromO + 1]
    if kk and kk > kmax then kmax, capAhead = kk, KCP[o - fromO + 1] end
  end
  PAL.kAhead, PAL.capAhead = kmax, capAhead

  -- Standing height each point is heading to, from its colour, then smoothed along the line (two passes of
  -- 1-2-1) so neighbouring blocks never differ by much: the red edge rises like a wave, not in steps.
  local TG = PAL.tg
  if not TG then TG = {} PAL.tg = TG end
  local nPts = toO - fromO + 1
  for i = 1, nPts do
    local tg = (KC[i] / PAL_STEPS - 0.68) / 0.30
    if tg < 0 or KCP[i] then tg = 0 elseif tg > 1 then tg = 1 end
    TG[i] = tg
  end
  for _ = 1, 2 do
    local p = TG[1]
    for i = 2, nPts - 1 do
      local c = TG[i]
      TG[i] = (p + 2 * c + TG[i + 1]) * 0.25
      p = c
    end
  end

  for o = fromO, toO do
    local j = idx(ci + o)
    local k = KC[o - fromO + 1]
    local col = PAL[k]
    if every > 1 and j % every ~= 0 then
      -- gap between chevrons
    elseif shape == nil then
      -- Line style: the strip rises where it is red and comes down as it turns into the other colours, a wave
      -- that travels along the line (same smoothed target and easing as the standing shapes)
      local h0, h1
      if S.waveH > 0.01 then
        local a = ANG[j] + (TG[o - fromO + 1] - ANG[j]) * ease
        ANG[j] = a
        h0, h1 = a * S.waveH, ANG[idx(j + 1)] * S.waveH
      end
      drawLine(j, S.lineW / 2, D[j] * 1.02, col, h0, h1)
    else
      local ca, sa = 1, 0
      if useTilt then
        local target = TG[o - fromO + 1]     -- only from the brake point on
        local a = ANG[j] + (target - ANG[j]) * ease
        ANG[j] = a
        if a > 0.02 then
          local th = a * 1.5707963
          ca, sa = math.cos(th), math.sin(th) * standPerM
        end
      end
      drawShape(j, shape, ca, sa, col)
    end
  end

  -- Marker across the line at each brake point: a flat bar plus a wall standing on its near edge. Each one is
  -- remembered between frames and eased (lerp) toward where the brake point is now, so it glides along the line
  -- instead of jumping from point to point, and its opacity eases toward how much braking is still needed
  -- (a hard stop is solid, a lift is faint): it fades as you slow down.
  if S.brakeMark and PAL.mark then
    local ke = 1 - math.exp(-frameDt * 12)
    local mk, new = PAL.mk or {}, {}
    -- BP runs from the farthest brake point to the nearest: only the nearest few get a marker (with the line
    -- drawn far ahead, every corner in view would otherwise carry its own circle and gear number)
    local first = math.max(1, nbp - math.max(1, math.floor(S.markCount + 0.5)) + 1)
    for b = first, nbp do
      local t = BP[b]
      local want = S.markShrink and math.min(1, math.max(0, BPD[b] / 120)) or 1
      local hit, hd
      for _, m in ipairs(mk) do
        if not m.used then
          local d = math.abs(((t - m.p + N / 2) % N) - N / 2)
          if d < 40 and (not hd or d < hd) then hit, hd = m, d end
        end
      end
      if hit then
        hit.used = true
        local d = ((t - hit.p + N / 2) % N) - N / 2
        hit.p = (hit.p + d * ke - 1) % N + 1
        hit.s = hit.s + (want - hit.s) * ke
        hit.g = PAL.gearFor(BPV[b], hit.g)
        new[#new + 1] = hit
      else
        new[#new + 1] = { p = t, s = want, g = PAL.gearFor(BPV[b]), used = true }
      end
    end
    for _, m in ipairs(new) do m.used = nil end
    PAL.mk = new
    for _, m in ipairs(new) do drawMark(m.p, m.s, m.g) end
  end
  -- Preview, to set the marker up without waiting for a braking zone: one at full size on the line a fixed
  -- distance ahead of the car, following it (the car's exact spline position, so it doesn't step)
  if S.markPreview and PAL.mark and PAL.spf then
    drawMark(PAL.spf + S.markPrev / STEP, 1, PAL.gearFor(math.max(v, 15)))
  end
end

function draw3D()
  if not ready or not S.show then return end
  Log.guard('draw3D', drawLine3D)
end

end

---------------------------------------------------------------------------
-- Window
---------------------------------------------------------------------------

do

local function offY(y) if ui.offsetCursorY then ui.offsetCursorY(y) end end

local function availW()
  local ok, w = pcall(ui.availableSpaceX)
  if ok and type(w) == 'number' and w > 50 then return w end
  return 360
end

local function header(text)
  offY(4)
  ui.textColored(text, C.title)
  ui.separator()
end

local function hint(text) ui.textColored(text, C.dim) end

-- Collapsible section (a plain header when the tree widget isn't there)
local function section(title, open, fn)
  if not ui.treeNode then header(title) fn() return end
  if open and ui.TreeNodeFlags and ui.TreeNodeFlags.DefaultOpen then
    ui.treeNode(title, ui.TreeNodeFlags.DefaultOpen, fn)
  else
    ui.treeNode(title, fn)
  end
end

-- Tooltip for the widget just drawn (skipped when the build has no tooltips)
local function tip(text)
  if text and ui.itemHovered and ui.setTooltip and ui.itemHovered() then ui.setTooltip(text) end
end

local function slider(key, label, min, max, fmt, rebuild, help)
  if ui.setNextItemWidth then ui.setNextItemWidth(availW()) end
  local val, changed = ui.slider('##' .. key, S[key], min, max, label .. ': ' .. fmt)
  tip(help)
  if changed then
    S[key] = val
    if ready then
      if rebuild == 'profile' then recomputeAll()
      elseif rebuild == 'geometry' then buildGeometry()
      elseif rebuild == 'palette' then buildPalette()
      elseif rebuild == 'shapes' then buildShapes()
      elseif rebuild == 'sides' then readSides() end
    end
  end
end

local function toggle(key, label, help)
  if ui.checkbox(label, S[key]) then S[key] = not S[key] end
  tip(help)
end

-- What each thing on the road means (Drive tab, top)
local function guide()
  hint('Line colour')
  ui.textColored('Green', C.green) ui.sameLine() ui.text('you have margin: keep going')
  ui.textColored('Yellow / orange', C.yellow) ui.sameLine() ui.text('a braking zone is coming')
  ui.textColored('Red', C.red) ui.sameLine() ui.text('brake once the red reaches your car')
  offY(4)
  hint('Circle on the road (brake marker)')
  ui.textWrapped('It sits at the brake point. It fades as the braking still needed gets smaller: ' ..
    'ease off the brake with it (trail braking) and let go when it is gone.')
  offY(4)
  hint('Number in the circle')
  ui.textWrapped('The gear to be in for the corner it leads to. Only the nearest corner has one; ' ..
    'Look > Brake marker sets how many, and how big.')
end

local function multColor(m)
  if m > 1.005 then return C.green
  elseif m < 0.995 then return C.orange end
  return C.grey
end

-- Brake distance bar (fills up as the brake point gets closer)
local function drawBrakeBar()
  local w, h = availW(), 8
  local p = ui.getCursor()
  local frac = 0
  if brakeIn then frac = 1 - math.min(1, brakeIn / 300) end
  ui.drawRectFilled(p, vec2(p.x + w, p.y + h), rgbm(1, 1, 1, 0.08), 3)
  if frac > 0 then
    ui.drawRectFilled(p, vec2(p.x + w * frac, p.y + h), hudColor, 3)
  end
  ui.dummy(vec2(w, h))
end

local function hud()
  ui.pushFont(ui.Font.Huge)
  ui.textColored(hudText, hudColor)
  ui.popFont()
  pcall(drawBrakeBar)
  offY(2)
  if nextCornerKmh then
    ui.text(string.format('Next corner  %.0f km/h  in %.0f m', nextCornerKmh, nextCornerDist))
  else
    ui.textColored('No slow corner in the next 800 m', C.dim)
  end
  ui.textColored(string.format('Speed  %.0f km/h', v * 3.6), C.grey)
  if learnMsg ~= '' and os.clock() - learnMsgTime < 8 then
    ui.textColored(learnMsg, C.info)
  end
end

-- Label layout: start each label on the outside of its corner (perpendicular to
-- the track), then nudge labels apart until they don't overlap each other or the
-- track. Cached until the map size or corner list changes.
local function buildMapLayout(w, h)
  local pad = 18
  local sx = math.max(1, mapMaxX - mapMinX)
  local sz = math.max(1, mapMaxZ - mapMinZ)
  local scale = math.min((w - pad * 2) / sx, (h - pad * 2) / sz)
  local ox = (w - sx * scale) / 2
  local oy = (h - sz * scale) / 2
  -- both axes flipped (x too, not only z): the game's own map has z pointing down, so flipping only z drew the
  -- track as a mirror image of it
  local function pr(i) return ox + (mapMaxX - MX[i]) * scale, oy + (mapMaxZ - MZ[i]) * scale end

  local stride = math.max(3, math.floor(N / 450))
  local TS = {}
  for i = 1, N, stride do
    local x, y = pr(i)
    TS[#TS + 1] = { x, y }
  end

  local labs = {}
  for _, c in ipairs(CORN) do
    local px, py = pr(c.m)
    local ax, ay = pr(idx(c.m - 5))
    local bx, by = pr(idx(c.m + 5))
    local tx, ty = bx - ax, by - ay
    local tl = math.max(1e-3, math.sqrt(tx * tx + ty * ty))
    local nx, ny = -ty / tl, tx / tl
    -- pick the side of the track with less stuff around
    local best, bestCount = 1, 1e9
    for _, s in ipairs({ 1, -1 }) do
      local qx, qy = px + nx * s * 18, py + ny * s * 18
      local cnt = 0
      for _, t in ipairs(TS) do
        if math.abs(t[1] - qx) < 16 and math.abs(t[2] - qy) < 10 then cnt = cnt + 1 end
      end
      if cnt < bestCount then best, bestCount = s, cnt end
    end
    local label = 'C' .. c.id
    labs[#labs + 1] = {
      c = c, label = label, px = px, py = py,
      x = px + nx * best * 18, y = py + ny * best * 18,
      w = 7 * #label + 4, h = 13,
    }
  end

  local function sgn(v) return v >= 0 and 1 or -1 end
  for _ = 1, 90 do
    for i, a in ipairs(labs) do
      local fx, fy = 0, 0
      for j, b in ipairs(labs) do
        if i ~= j then
          local dx, dy = a.x - b.x, a.y - b.y
          local ovx = (a.w + b.w) / 2 + 3 - math.abs(dx)
          local ovy = (a.h + b.h) / 2 + 2 - math.abs(dy)
          if ovx > 0 and ovy > 0 then
            if ovx < ovy then fx = fx + sgn(dx) * ovx * 0.5 else fy = fy + sgn(dy) * ovy * 0.5 end
          end
        end
        -- keep off every corner dot
        local ddx, ddy = a.x - b.px, a.y - b.py
        if math.abs(ddx) < a.w / 2 + 4 and math.abs(ddy) < a.h / 2 + 4 then
          fx, fy = fx + sgn(ddx) * 1.2, fy + sgn(ddy) * 1.2
        end
      end
      for _, t in ipairs(TS) do
        local dx, dy = a.x - t[1], a.y - t[2]
        if math.abs(dx) < a.w / 2 + 3 and math.abs(dy) < a.h / 2 + 3 then
          fx, fy = fx + sgn(dx) * 0.8, fy + sgn(dy) * 0.8
        end
      end
      -- don't drift too far from its corner
      local dx, dy = a.px - a.x, a.py - a.y
      local d = math.sqrt(dx * dx + dy * dy)
      if d > 34 then fx, fy = fx + dx / d * (d - 34) * 0.15, fy + dy / d * (d - 34) * 0.15 end
      a.x = math.min(w - a.w / 2 - 2, math.max(a.w / 2 + 2, a.x + fx))
      a.y = math.min(h - a.h / 2 - 2, math.max(a.h / 2 + 2, a.y + fy))
    end
  end

  return { w = w, h = h, n = #CORN, pr = pr, labs = labs }
end

local function drawMap(w, h)
  local origin = ui.getCursor()
  if not mapLayout or mapLayout.w ~= w or mapLayout.h ~= h or mapLayout.n ~= #CORN then
    mapLayout = buildMapLayout(w, h)
  end
  local L = mapLayout
  local ox, oy = origin.x, origin.y
  local function proj(i)
    local x, y = L.pr(i)
    return vec2(ox + x, oy + y)
  end
  ui.drawRectFilled(origin, vec2(ox + w, oy + h), rgbm(0, 0, 0, 0.18), 6)

  local stride = 6
  local prev = proj(1)
  for i = 1 + stride, N + stride, stride do
    local j = idx(i)
    local cur = proj(j)
    ui.drawLine(prev, cur, multColor(GM[j] or 1), 3)
    prev = cur
  end

  for _, a in ipairs(L.labs) do
    local c = a.c
    local active = pass and pass.c == c
    local col = active and rgbm(1, 1, 0.5, 1) or multColor(c.mult)
    local p = vec2(ox + a.px, oy + a.py)
    -- leader line to the nearest edge of the label box
    local ex = math.max(a.x - a.w / 2, math.min(a.px, a.x + a.w / 2))
    local ey = math.max(a.y - a.h / 2, math.min(a.py, a.y + a.h / 2))
    ui.drawLine(p, vec2(ox + ex, oy + ey), rgbm(col.r, col.g, col.b, 0.5), 1)
    ui.drawCircleFilled(p, active and 4 or 2.5, col)
    ui.setCursor(vec2(ox + a.x - a.w / 2 + 2, oy + a.y - a.h / 2 - 1))
    ui.textColored(a.label, col)
  end

  ui.drawCircleFilled(proj(ci), 5, rgbm(1, 1, 1, 1))
  ui.setCursor(origin)
  ui.dummy(vec2(w, h))
end

local LAST_COLOR = {
  ['faster'] = C.green, ['at limit'] = C.green, ['clean'] = C.grey,
  ['spin'] = C.red, ['off track'] = C.red,
}

-- The corner you are in, or the next one ahead
local function focusCorner()
  local z = ZONE[ci]
  if z then return CORN[z] end
  local best, bd = nil, 1e9
  for _, c in ipairs(CORN) do
    local d = fwdSteps(ci, c.m)
    if d < bd then best, bd = c, d end
  end
  return best
end

local manualPageTime = -100   -- after pressing < or >, auto paging waits a bit

local function cornersTable()
  if #CORN == 0 then
    hint('No corners detected yet.')
    return
  end
  local pages = math.max(1, math.ceil(#CORN / ROWS_PER_PAGE))
  -- follow the car: show the page of the corner you're in / approaching
  if os.clock() - manualPageTime > 10 then
    local fc = focusCorner()
    if fc then S.page = math.ceil(fc.id / ROWS_PER_PAGE) end
  end
  if S.page > pages then S.page = pages end
  if S.page < 1 then S.page = 1 end
  local gain, timedN = totalGain()
  if timedN > 0 then
    local gs = math.abs(gain) < 0.005 and '0.00' or string.format('%s%.2f', gain >= 0 and '-' or '+', math.abs(gain))
    ui.textColored(string.format('Learning gain: %s s per lap  (%d corners timed)', gs, timedN),
      gain >= 0 and C.green or C.orange)
  else
    hint('Lap time gain shows up after your first clean passes.')
  end
  ui.pushFont(ui.Font.Monospace)
  ui.textColored('Corner Target Grip  Brake  Best    Gain toAI  Clean Last', C.title)
  local from = (S.page - 1) * ROWS_PER_PAGE + 1
  local shown = 0
  for i = from, math.min(#CORN, from + ROWS_PER_PAGE - 1) do
    local c = CORN[i]
    local g = cornerGain(c)
    local bestS = c.bestT > 0 and string.format('%5.2fs', c.bestT) or '   -  '
    local gainS = g and (math.abs(g) < 0.005 and ' 0.00' or string.format('%+5.2f', -g)) or '   - '
    local function r0(x) local y = math.floor(x + 0.5) if y == 0 then return 0 end return y end
    local lineS
    if c.useOwn then
      lineS = 'YOU'
    elseif c.bestT > 0 then
      lineS = string.format('%+.2f', c.bestT - aiVirtualTime(c))
    else
      lineS = 'AI'
    end
    local line = string.format('C%-4d %4.0f  %+4d%% %+4dm  %s %s %-5s %2d/%-2d ',
      c.id, VT[c.m] * 3.6, r0((c.mult - 1) * 100), r0(brakeShift(c)), bestS, gainS,
      lineS, c.clean, c.passes)
    local active = pass and pass.c == c
    ui.textColored(line, active and rgbm(1, 1, 0.5, 1) or multColor(c.mult))
    ui.sameLine(0, 0)
    ui.textColored(c.last or '', LAST_COLOR[c.last or ''] or C.grey)
    shown = shown + 1
  end
  for _ = shown + 1, ROWS_PER_PAGE do ui.text(' ') end   -- keep the height fixed
  ui.popFont()
  offY(2)
  if ui.button('  <  ') and S.page > 1 then S.page = S.page - 1 manualPageTime = os.clock() end
  ui.sameLine()
  ui.text(string.format('Page %d / %d', S.page, pages))
  ui.sameLine()
  if ui.button('  >  ') and S.page < pages then S.page = S.page + 1 manualPageTime = os.clock() end
  hint('Brake: metres later (+) / earlier (-) than untrained.')
end

-- Button that shows as selected (filled green) when active
local hasStyleColor = ui.pushStyleColor ~= nil and ui.StyleColor ~= nil
local function choiceButton(label, selected, w)
  local pushed = 0
  if selected and hasStyleColor then
    local ok = pcall(function()
      ui.pushStyleColor(ui.StyleColor.Button, rgbm(0.18, 0.55, 0.28, 1))
      pushed = pushed + 1
      ui.pushStyleColor(ui.StyleColor.ButtonHovered, rgbm(0.22, 0.65, 0.33, 1))
      pushed = pushed + 1
      ui.pushStyleColor(ui.StyleColor.ButtonActive, rgbm(0.15, 0.48, 0.24, 1))
      pushed = pushed + 1
    end)
    if not ok then end
  end
  local text = label
  if selected and pushed == 0 then text = '> ' .. label .. ' <' end
  local clicked = ui.button(text, vec2(w, 0))
  if pushed > 0 then ui.popStyleColor(pushed) end
  return clicked
end

local function tabDrive()
  section('What am I looking at?', false, guide)
  header('Line')
  toggle('show', 'Show line')
  ui.sameLine()
  hint('  Ctrl+Shift+D')
  offY(4)
  ui.text('Style')
  local bw = math.floor((availW() - 8 * (#STYLE_NAMES - 1)) / #STYLE_NAMES)
  for i = 1, #STYLE_NAMES do
    if i > 1 then ui.sameLine() end
    if choiceButton(STYLE_NAMES[i], math.floor(S.style + 0.5) == i, bw) then S.style = i end
  end
  if math.floor(S.style + 0.5) ~= 3 then
    offY(4)
    toggle('domino', '3D domino (red blocks stand up)')
  end
  -- the settings of the style you picked, right under the choice
  do
    local style = math.floor(S.style + 0.5)
    offY(4)
    local wk = ({ 'blkW', 'arrW', 'lineW', 'chvW' })[style]
    local lo, hi = 0.10, 2.00
    if style == 3 then lo, hi = 0.05, 1.50 elseif style == 4 then lo, hi = 0.20, 3.00 end
    slider(wk, 'Width', lo, hi, '%.2f m', style ~= 3 and 'shapes' or nil)
    if style == 3 then slider('waveH', 'Wave height (red part)', 0.0, 1.5, '%.2f m') end
    if style == 2 then slider('arrArm', 'Thickness', 0.05, 0.60, '%.2f m', 'shapes') end
    if style == 4 then
      slider('chvArm', 'Thickness', 0.05, 0.60, '%.2f m', 'shapes')
      slider('gap', 'Spacing', 2, 12, '%.0f m')
    end
    slider('height', 'Height', 0.00, 0.50, '%.2f m', 'geometry')
  end
  toggle('brakeMark', 'Brake point marker', 'A circle where you should brake. It fades as less braking is needed: ease off the brake with it.')
  toggle('hideGameLine', "Turn off the game's ideal line")
  if S.hideGameLine and PAL.idealOn then hint("Game's ideal line is on: press I") end
  toggle('soloOnly', 'Learn speed only when alone on track')
  if S.soloOnly and (PAL.trafficN or 0) > 0 then hint('Other cars on track: not learning speed right now') end
  offY(4)
  if ui.checkbox('Fastest line for this car', S.optimal) then
    S.optimal = not S.optimal
    if S.optimal then
      if opt.line then finishTrack(opt.line) elseif not opt.running then startOptimizer() end
    else
      finishTrack(nil)
    end
  end
  if not S.optimal then
    hint('AI line')
  elseif not opt.line then
    ui.textColored('Not available: ' .. tostring(opt.status), C.orange)
  elseif opt.running then
    ui.textColored(string.format('Tuning for this car: %.0f%%', opt.progress * 100), C.info)
  else
    local gain = (opt.lapAI > 0 and opt.lapOpt > 0) and string.format('  (%.2f s faster than AI)', opt.lapAI - opt.lapOpt) or ''
    ui.textColored('Ready' .. gain, C.green)
    if opt.hasSides then
      ui.sameLine()
      if ui.button('Recompute') then startOptimizer(true) end
    end
  end
end

local function fmtLap(t)
  local m = math.floor(t / 60)
  return string.format('%d:%06.3f', m, t - m * 60)
end

-- Sector times of the main car. The game keeps them as 0-based arrays in milliseconds; this gives seconds per
-- sector (0 = no time yet) and how many there are.
local function readSplits(arr)
  local out, n = {}, 0
  if arr then
    local okN, cnt = pcall(function() return #arr end)
    n = okN and type(cnt) == 'number' and cnt or 0
    for i = 0, n - 1 do
      local okV, x = pcall(function() return arr[i] end)
      out[i + 1] = (okV and type(x) == 'number' and x > 0) and x / 1000 or 0
    end
  end
  return out, n
end

local function fmtSec(x)
  if x <= 0 then return '   -   ' end
  if x < 60 then return string.format('%7.3f', x) end
  return fmtLap(x)
end

-- Sector table: this lap so far, last lap, best, and last against best. False if the track has no sectors.
local function sectorsTable()
  local okC, car = pcall(ac.getCar, 0)
  if not okC or not car then return false end
  local cur, nc = readSplits(field(car, 'currentSplits'))
  local last, nl = readSplits(field(car, 'lastSplits'))
  local best, nb = readSplits(field(car, 'bestSplits'))
  local n = math.max(nc, nl, nb)
  if n < 2 then return false end
  -- the game may give running totals instead of sector times: if the last one adds up to the last lap, take
  -- the differences
  local lapPrev = (field(car, 'previousLapTimeMs') or 0) / 1000
  if lapPrev > 10 and nl >= 2 and last[nl] > 0 then
    local rising = true
    for i = 2, nl do if last[i] <= last[i - 1] then rising = false end end
    PAL.cumSplits = rising and math.abs(last[nl] - lapPrev) < 0.015 * lapPrev
  end
  if PAL.cumSplits then
    for _, arr in ipairs({ last, cur }) do
      for i = n, 2, -1 do
        if arr[i] and arr[i] > 0 and arr[i - 1] and arr[i - 1] > 0 then arr[i] = arr[i] - arr[i - 1] end
      end
    end
  end
  ui.pushFont(ui.Font.Monospace)
  ui.textColored('Sector   Now      Last     Best      Gap', C.title)
  local sumBest, allBest = 0, true
  for i = 1, n do
    local l, b = last[i] or 0, best[i] or 0
    local gap = (l > 0 and b > 0) and l - b or nil
    ui.textColored(string.format('S%-2d   %s %s %s  ', i, fmtSec(cur[i] or 0), fmtSec(l), fmtSec(b)), C.grey)
    ui.sameLine(0, 0)
    ui.textColored(gap and string.format('%+6.2f', gap) or '    - ', gap and (gap <= 0.005 and C.green or (gap < 0.5 and C.yellow or C.orange)) or C.grey)
    if b > 0 then sumBest = sumBest + b else allBest = false end
  end
  ui.popFont()
  if allBest and sumBest > 0 then
    ui.textColored('Best sectors added up  ' .. fmtLap(sumBest), C.violet)
  end
  return true
end

local function tabLaps()
  -- Ideal: the lap time of the line being drawn, at the limit of this car (no margins), so it is a target
  -- more than something to match. Falls back to the reference line when the car's own line isn't there.
  local ideal = (S.optimal and opt.lapOpt > 0) and opt.lapOpt or aiLapT
  ui.textColored('Ideal      ' .. fmtLap(ideal), C.violet)
  if bestLapMs > 0 then
    local gap = bestLapMs / 1000 - ideal
    ui.textColored('Your best  ' .. fmtLap(bestLapMs / 1000), C.grey)
    ui.textColored(string.format('Gap        %+.2f s', gap), gap <= 0 and C.green or (gap < 2 and C.yellow or C.orange))
  else
    hint('Your best lap shows up after you finish a lap.')
  end
  header('Sectors')
  if not sectorsTable() then hint('This track has no sector times.') end

  -- learning is automatic and always on: this is only to look at it
  offY(6)
  section('What it learned', false, function()
    cornersTable()
    offY(6)
    if ui.button('Reset learning') then
      resetCorners()
      applyGM()
      applyLines()
      computeProfile()
      saveLearning()
      setMsg('Learning reset for this car and track')
    end
    section('Track map', false, function()
      local ok, e = pcall(drawMap, math.floor(availW()), 240)
      if not ok then ui.text('Map unavailable: ' .. tostring(e)) end
    end)
  end)
end

-- Three colour buttons (click to pick) and a reset
local DEFAULT_COLORS = {
  colGo = { 0.05, 0.85, 0.00 }, colWarn = { 1.00, 0.85, 0.00 }, colBrake = { 1.00, 0.04, 0.02 },
  markCol = { 0.75, 0.30, 1.00 },
}
local PICKER_FLAGS = ui.ColorPickerFlags and (ui.ColorPickerFlags.NoAlpha + ui.ColorPickerFlags.NoSidePreview) or nil
local function colors()
  for i, item in ipairs({ { 'colGo', 'Clear' }, { 'colWarn', 'Ready' }, { 'colBrake', 'Brake' }, { 'markCol', 'Brake marker' } }) do
    if i % 2 == 0 then ui.sameLine(0, 24) end
    local key = item[1]
    -- the swatch opens a colour picker popup; the picker edits the colour in place
    if ui.colorButton('##' .. key, S[key], PICKER_FLAGS, vec2(22, 22)) then
      buildPalette()
    end
    if ui.itemClicked(ui.MouseButton.Left) then
      ui.popup(function()
        if ui.colorPicker('##pick' .. key, S[key], PICKER_FLAGS) then buildPalette() end
      end)
    end
    ui.sameLine(0, 4)
    ui.text(item[2])
  end
  offY(2)
  if ui.button('Reset colours##colors') then
    for key, d in pairs(DEFAULT_COLORS) do S[key] = rgb(d[1], d[2], d[3]) end
    buildPalette()
  end
end

local function tuning()
  if model then
    slider('gripMult', 'Grip', 0.70, 1.30, 'x%.2f', 'profile')
    slider('brakeMult', 'Braking', 0.70, 1.30, 'x%.2f', 'profile')
  else
    ui.textColored('Car data not available, using manual values', C.orange)
    slider('gripG', 'Lateral grip', 0.8, 2.5, '%.2f g', 'profile')
    slider('brakeG', 'Braking', 0.8, 2.5, '%.2f g', 'profile')
    slider('aero', 'Downforce', 0.0, 2.0, '%.2fx', 'profile')
  end
  slider('wetLoss', 'Wet grip loss (slicks)', 0.0, 1.2, '%.2f', 'profile')
  slider('wetClear', 'Wet: distance from the edges', 0.0, 3.0, '%.1f m')
  slider('safety', 'Corner margin', 0.80, 1.00, '%.2f', 'profile')
  slider('brakeSafety', 'Braking margin', 0.80, 1.00, '%.2f', 'profile')
  hint('1.00 = on the limit. Warns too late: lower it. Too early: raise it.')
end

-- What the app is reading (sky, grip, water): for tuning night and wet weather
local function diagnostics()
  hint(string.format('sky %s  night %.0f%%  now %.1f  (d: %.1f  n: %.1f)',
    PAL.sky and string.format('%.4f', PAL.sky) or 'n/a', (PAL.night or 0) * 100,
    PAL.m or 0, PAL.dayB or 0, PAL.nightB or 0))
  local okG, simG = pcall(ac.getSim)
  local function num(k, f) local v = okG and simG and simG[k] return type(v) == 'number' and string.format(f, v) or 'n/a' end
  hint(string.format('grip %s  wetness %s  water %s  rain %s', num('roadGrip', '%.3f'), num('rainWetness', '%.2f'),
    num('rainWater', '%.2f'), num('rainIntensity', '%.2f')))
  hint(string.format('model grip used: %s', modelInputs and modelInputs.roadGrip and string.format('%.3f', modelInputs.roadGrip) or 'none (1.0)'))
  toggle('probe', 'Log surface probe to probe.log')
  if S.probe then hint(string.format('probe: %d samples (every 30 m, saved every 10 s)', PAL.probeLines and #PAL.probeLines or 0)) end
  toggle('edgeLog', 'Wet edge test: log slip by distance to the edge')
  if S.edgeLog then
    local E = PAL.edgeT
    hint(string.format('wet edge test: %.0f s cornering (%.0f s wet), file wetedge_c%03d_*.log, saved every 10 s',
      E and E.sec or 0, E and E.wetSec or 0, math.floor(S.wetClear * 100 + 0.5)))
  end
end

local function tabLook()
  section('Colours', true, colors)

  section('Brightness', true, function()
    slider('bright', 'Day', 0.3, 15.0, '%.1f', 'palette')
    slider('nightBright', 'Night', 0.3, 15.0, '%.1f', 'palette')
    toggle('nightPreview', 'Preview night')
  end)

  section('Line', true, function()
    slider('ahead', 'Distance ahead', 100, 3000, '%.0f m')
    slider('warnShare', 'Ready zone', 10, 150, '%.0f%%')
  end)

  section('Brake marker', false, function()
    slider('markCount', 'Markers at once', 1, 4, '%.0f', nil, 'How many brake markers show: the nearest ones. With 1 you only see the next corner.')
    slider('markW', 'Size', 0.5, 10.0, '%.1f m')
    slider('markX', 'Side (+ right)', -10.0, 10.0, '%.1f m')
    slider('markY', 'Up / down', -0.30, 3.00, '%.2f m')
    slider('markF', 'Forward / back', -30.0, 30.0, '%.0f m')
    toggle('markShrink', 'Fade as braking eases', 'The circle fades as the braking still needed gets smaller: ease off the brake with it.')
    toggle('markGear', 'Show the gear to drop to', 'The number in the circle: the gear to be in for that corner.')
    if S.markGear then slider('markGearSize', 'Gear number size', 0.3, 2.0, '%.1fx') end
    toggle('markPreview', 'Preview: show it on the line ahead of the car')
    if S.markPreview then slider('markPrev', 'Preview distance', 5.0, 60.0, '%.0f m') end
    if ui.button('Reset marker##mark') then
      S.markX, S.markY, S.markF, S.markW, S.markCount, S.markGearSize = 0, 0, 0, 4.0, 1, 0.7
    end
  end)
end

-- Signature: author and where to reach them. The version is read from manifest.ini, so it never goes stale.
PAL.credits = { app = 'CarLine', author = 'Brollix', discord = 'Brollix' }
local function appVersion()
  if PAL.version then return PAL.version end
  local ok, text = pcall(function() return io.load(__dirname .. '/manifest.ini') end)
  PAL.version = (ok and type(text) == 'string' and text:match('VERSION%s*=%s*([%w%.%-]+)')) or 'dev'
  return PAL.version
end

local function tabAbout()
  local c = PAL.credits
  header('About')
  ui.text(c.app .. ' v' .. appVersion())
  hint('Made by ' .. c.author)
  offY(6)
  header('Feedback')
  ui.text('Discord: ' .. c.discord)
  ui.sameLine()
  if ui.button('Copy##discord') then pcall(ac.setClipboardText, c.discord) end
  hint('Bugs, ideas or how it drives for you: find me there.')
end

local TABS = {
  { 'Drive', function() tabDrive() section('Car tuning', false, tuning) section('Diagnostics', false, diagnostics) end },
  { 'Look', tabLook },
  { 'Laps', tabLaps },
  { 'About', tabAbout },
}

-- Compact window: just the brake call and the bar
local function hudWindow()
  if not ready then
    hint(err and 'CarLine: error' or 'Loading...')
    return
  end
  ui.pushFont(ui.Font.Huge)
  ui.textColored(hudText, hudColor)
  ui.popFont()
  pcall(drawBrakeBar)
  if nextCornerKmh then
    ui.textColored(string.format('%.0f km/h in %.0f m', nextCornerKmh, nextCornerDist), C.grey)
  end
  -- the settings are in the other window, and the HUD is the one most people have open: say so until they open it once
  if not S.configSeen then hint('Settings: enable "CarLine" in the apps bar') end
end

local function mainWindow()
  S.configSeen = true       -- this function only runs while the window is open
  if err then
    ui.textColored('Error: ' .. err, C.red)
    hint('Details in carline.log, in the app folder.')
    return
  end
  if not ready then
    ui.text('Loading racing line...')
    return
  end

  hud()
  if Log.lastError then
    ui.textColored('Error: ' .. Log.lastError, C.red)
    hint('Details in carline.log, in the app folder.')
  end
  offY(6)

  if ui.tabBar and ui.tabItem then
    ui.tabBar('##carLineTabs', function()
      for _, t in ipairs(TABS) do
        ui.tabItem(t[1], t[2])
      end
    end)
  else
    for i, t in ipairs(TABS) do
      if i > 1 then ui.sameLine() end
      if ui.button((S.tab == i and '> ' or '') .. t[1]) then S.tab = i end
    end
    ui.separator()
    if not TABS[S.tab] then S.tab = 1 end
    TABS[S.tab][2]()
  end
end

function windowHud(dt) Log.guard('HUD window', hudWindow) end
function windowMain(dt) Log.guard('main window', mainWindow) end

end
