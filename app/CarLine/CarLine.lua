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
local Log = require('cl_log')
local Cfg = require('cl_cfg')
local St = require('cl_state')

local S, C = Cfg.S, Cfg.C
local STEP, AERO_C, G, VCAP, PAL_STEPS = Cfg.STEP, Cfg.AERO_C, Cfg.G, Cfg.VCAP, Cfg.PAL_STEPS

-- State shared with the other modules is in cl_state (St, owners table there). What is assigned is read as
-- St.name; the tables that are only filled in place are aliased here under the same names.
local P, D, K, VT, VP, VTB = St.P, St.D, St.K, St.VT, St.VP, St.VTB
local VPB = {}
-- P/DA/KA = AI line. PE/D/K = line actually drawn (AI line + your own corners).
local PE, DA, KA = St.PE, St.DA, St.KA
local SAX, SAZ = St.SAX, St.SAZ         -- AI line sideways direction (for lateral offsets)
local OFF = St.OFF                  -- lateral offset of the drawn line from the AI line (m)
local VTA = {}
local VPA = St.VPA         -- AI line at the limit (no safety margin) -> virtual time
-- Acceleration the car really has at full throttle, learned per 10 km/h (m/s^2)
local ACCL = St.ACCL
local vPrevAcc = nil
local aiLapErr = 0     -- uncertainty of the AI line virtual lap time
local TMPT, TMPP = {}, {}
local OWN_MAX_DEV = 1.5         -- within this many metres of the AI line = "on the AI line"
local GM = St.GM
local BX, BY, BZ = {}, {}, {}
local FX, FY, FZ = {}, {}, {}
local SX, SY, SZ = {}, {}, {}      -- sideways direction; SY = height gained per metre towards +sideways (banking)
local ANG = {}
local Q1, Q2, Q3, Q4 = vec3(), vec3(), vec3(), vec3()
local PAL = St.pal
local KC = {}             -- colour index of each drawn block, this frame

local built = false

local ZONE = St.ZONE
local MX, MZ = St.MX, St.MZ      -- track points rotated for the map

local applyLines   -- defined further down (needs the track build helpers)

local idx, fwdSteps, field = St.idx, St.fwdSteps, St.field
local setMsg = St.setMsg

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
  for i = 1, St.N do
    local a, b = PE[i], PE[idx(i + 1)]
    local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
    local lh = math.max(1e-4, math.sqrt(dx * dx + dz * dz))
    local l3 = math.max(1e-4, math.sqrt(dx * dx + dy * dy + dz * dz))
    BX[i], BY[i], BZ[i] = a.x, a.y + S.height, a.z
    FX[i], FY[i], FZ[i] = dx / l3, dy / l3, dz / l3
    SX[i], SZ[i] = dz / lh, -dx / lh
    -- banking: the road's slope towards this point's own +sideways side (capped at 0.5 = 27 degrees)
    local gx, gz = PAL.gradX, PAL.gradZ
    SY[i] = gx and math.max(-0.5, math.min(0.5, gx[i] * SX[i] + gz[i] * SZ[i])) or 0
    ANG[i] = ANG[i] or 0
  end
end

-- Car model (carmodel.lua): lateral, braking and acceleration capability per speed
local modelErr = nil
local CAL = St.CAL   -- learned from the g-forces the car reaches (per car)

local function usingCar() return St.model ~= nil end   -- grip, braking and acceleration always come from the car's data

-- Max lateral acceleration (m/s^2) at a speed
local function latAcc(v)
  if usingCar() then return St.model.lat(v) * S.gripMult * CAL.lat end
  return S.gripG * G + AERO_C * S.aero * v * v
end

-- Max braking deceleration (m/s^2) at a speed
local function brakeAcc(v)
  if usingCar() then return St.model.brake(v) * S.brakeMult * CAL.brake end
  return S.brakeG * G + AERO_C * S.aero * v * v
end

local function accelAt(v)
  local b = math.floor(v * 3.6 / 10)
  local a = ACCL[b]
  if a and a > 0.3 then return a end
  if usingCar() then return St.model.accel(v) end
  -- default until learned: roughly a GT3 (about 0.9 g low down, fading near top speed)
  local vt = math.max(60, St.vTopSeen > 40 and St.vTopSeen * 1.03 or 300 / 3.6)
  return math.max(0.3, 0.9 * G * (1 - (v / vt) ^ 2))
end

-- Highest speed where the available lateral grip covers the curvature (k * v^2)
local function cornerSpeed(k, mult)
  -- on a wet road the car model also gives a top speed for the straights (aquaplaning)
  local cap = (usingCar() and St.model and St.model.vWetCap) or VCAP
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
  for i = 1, St.N do
    local gm = (useGM and (GM[i] or 1) or 1) * gs
    local vmax = cornerSpeed(kk[i], sf * gm)
    vt[i] = vmax
    vp[i] = vmax
  end
  for _ = 1, 2 do
    for i = St.N, 1, -1 do
      local nv = vp[idx(i + 1)]
      local a = sb * gs * brakeAcc(nv) * ((useGM and PAL.bm and PAL.bm[i]) or 1)
      local lim = math.sqrt(nv * nv + 2 * a * dd[i])
      if lim < vp[i] then vp[i] = lim end
    end
  end
  if withAccel then
    for _ = 1, 2 do
      for i = 1, St.N do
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
  for i = 1, St.N do t = t + dd[i] / math.max(1, vp[i]) end
  return t
end

-- Drawn line (with learning) + AI line at the limit (for the virtual time)
local function computeProfile()
  profileInto(VT, VP, K, D, S.safety, S.brakeSafety, true)
  profileInto(VTA, VPA, KA, DA, 1.0, 1.0, true, true)
  St.aiLapT = lapTimeOf(VPA, DA)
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
  return dataFolder() .. '/learn_' .. St.saveKey .. (suffix or '') .. '.txt'
end

---------------------------------------------------------------------------
-- Car model: built from the car's data, rebuilt when live inputs change
---------------------------------------------------------------------------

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
  modelKey, St.modelInputs = key, o
  local ok, m, e = pcall(CarModel.build, carSource(), o)
  if ok and m then
    St.model, modelErr = m, nil
    local i = m.info
    Log.write('info', string.format('car model %s: %s, %.0f kg, mu %.2f/%.2f, ClA %.2f, CdA %.2f, ABS %s, top %.0f km/h, grip used %.3f (wet tyre %s), aquaplaning from %.0f km/h, wet top speed %s (inputs %s)',
      St.carId, tostring(i.compound), i.mass, i.muF, i.muR, i.claF + i.claR, i.cda, tostring(i.abs), m.vTop * 3.6,
      i.gripUsed or 0, tostring(i.wetTyre), (i.vHydro or 0) * 3.6,
      m.vWetCap and string.format('%.0f km/h', m.vWetCap * 3.6) or 'none', key))
    Log.write('info', 'compounds ' .. St.carId .. ': ' .. tostring(i.compounds))
    if m.gearFor then
      local t = {}
      for _, kmh in ipairs({ 50, 80, 110, 150, 200, 250 }) do
        local g, rpm = m.gearFor(kmh / 3.6)
        t[#t + 1] = string.format('%d km/h: %s (%.0f rpm)', kmh, g and tostring(g) or '-', rpm or 0)
      end
      Log.write('info', 'gear for a corner at ' .. table.concat(t, ', '))
    end
  else
    St.model, modelErr = nil, tostring(ok and e or m)
    Log.write('error', 'car model ' .. St.carId .. ': ' .. modelErr)
  end
  return true
end

local function calPath() return dataFolder() .. '/calib_' .. sanitize(St.carId) .. '.txt' end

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
  if not St.model or not S.calibrate then return end
  if field(ac.getSim(), 'isPaused') then return end
  local acc = field(car, 'acceleration')
  local wo = field(car, 'wheelsOutside')
  if not acc or St.v < 12 or (type(wo) == 'number' and wo > 0) then
    latF, brkF = 0, 0
    return
  end
  local k = math.min(1, dt / 0.35)
  latF = latF + (math.abs(acc.x) * G - latF) * k
  local brk = field(car, 'brake') or 0
  brkF = brkF + ((brk > 0.5 and math.max(0, -St.accSmooth) or 0) - brkF) * k
  local b = math.floor(St.v * 3.6 / 10)
  if latF > (SEEN_LAT[b] or 0) and latF < St.model.lat(St.v) * CAL_MAX then SEEN_LAT[b] = latF end
  if brkF > (SEEN_BRK[b] or 0) and brkF < St.model.brake(St.v) * CAL_MAX then SEEN_BRK[b] = brkF end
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
  if not St.model then return false end
  local lat = math.max(CAL.lat, seenRatio(SEEN_LAT, St.model.lat))
  local brake = math.max(CAL.brake, seenRatio(SEEN_BRK, St.model.brake))
  if lat - CAL.lat < 0.01 and brake - CAL.brake < 0.01 then return false end
  CAL.lat, CAL.brake = lat, brake
  saveCalibration()
  setMsg(string.format('Car is stronger than its data: grip x%.2f, braking x%.2f', lat, brake))
  return true
end

end

local function applyGM()
  for i = 1, St.N do GM[i] = 1 end
  -- braking factor per point (learned: how much harder than the model you really slow down before a corner)
  local bm = PAL.bm
  if not bm then bm = {} PAL.bm = bm end
  for i = 1, St.N do bm[i] = 1 end
  for _, c in ipairs(St.CORN) do
    if (c.bmult or 1) > 1.0001 then
      for o = -c.zsOff, 0 do
        local j = idx(c.m + o)
        if c.bmult > bm[j] then bm[j] = c.bmult end
      end
    end
  end
  for _, c in ipairs(St.CORN) do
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
  local t = { 'N;' .. St.N }
  for _, c in ipairs(St.CORN) do
    t[#t + 1] = string.format('%d;%.5f;%d;%d;%.3f;%.4f;%.4f;%d;%.4f;%.4f;%.4f;%d;%d;%.4f', c.m, c.mult, c.passes,
      c.clean, c.bestV, c.bestT, c.baseSum, c.baseN, c.lastT, c.ownT, c.aiBestT, c.useOwn and 1 or 0, c.ownStart or 0,
      c.bmult or 1)
  end
  local acc = {}
  for b = 0, 40 do acc[#acc + 1] = string.format('%.3f', ACCL[b] or 0) end
  t[#t + 1] = 'A;' .. string.format('%.2f', St.vTopSeen) .. ';' .. table.concat(acc, ',')
  t[#t + 1] = 'B;' .. string.format('%d', St.bestLapMs)
  for _, c in ipairs(St.CORN) do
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
  if #lines == 0 or lines[1] ~= 'N;' .. St.N then return false end
  local byM = {}
  for _, c in ipairs(St.CORN) do byM[c.m] = c end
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
      St.vTopSeen = tonumber(f[2]) or 0
      local b = 0
      for num in f[3]:gmatch('[^,]+') do
        local a = tonumber(num) or 0
        ACCL[b] = a > 0 and a or nil
        b = b + 1
      end
    elseif f[1] == 'B' and f[2] then
      St.bestLapMs = tonumber(f[2]) or 0
    elseif f[1] == 'L' and f[2] and f[3] then
      local cc = byM[tonumber(f[2])]
      if cc then
        cc.own = {}
        for num in f[3]:gmatch('[^,]+') do cc.own[#cc.own + 1] = tonumber(num) or 0 end
      end
    end
  end
  for _, c in ipairs(St.CORN) do
    if c.useOwn and not c.own then c.useOwn = false end
  end
  return true
end

local function saveLearning(suffix)
  return writeFile(learnPath(suffix), serialize())
end

local function resetCorners()
  for _, c in ipairs(St.CORN) do
    c.mult, c.passes, c.clean, c.bestV, c.last = 1, 0, 0, 0, ''
    c.bmult, c.pend = 1, nil
    c.bestT, c.baseSum, c.baseN, c.lastT, c.lastDelta = 0, 0, 0, 0, nil
    c.ownT, c.aiBestT, c.useOwn, c.own, c.ownStart, c.aiVirtT = 0, 0, false, nil, 0, 0
  end
  St.bestLapMs = 0
end

local function resetLines()
  for _, c in ipairs(St.CORN) do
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
  St.CORN = {}
  for i = 1, St.N do ZONE[i] = nil end
  local win = math.floor(60 / STEP)
  for i = 1, St.N do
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
          St.CORN[#St.CORN + 1] = { m = i, mult = 1, bmult = 1, passes = 0, clean = 0, bestV = 0, last = '', vEntry = before,
            bestT = 0, baseSum = 0, baseN = 0, lastT = 0,
            ownT = 0, aiBestT = 0, useOwn = false, own = nil, ownStart = 0, aiVirtT = 0 }
        end
      end
    end
  end
  table.sort(St.CORN, function(a, b) return a.m < b.m end)
  local nC = #St.CORN
  local cum, acc = {}, 0
  for i = 1, St.N do cum[i] = acc acc = acc + D[i] end
  for id, c in ipairs(St.CORN) do
    c.id = id
    c.km = cum[c.m] / 1000
    local prev = St.CORN[((id - 2) % nC) + 1]
    local nxt = St.CORN[(id % nC) + 1]
    local gapPrev = nC > 1 and fwdSteps(prev.m, c.m) or St.N
    local gapNext = nC > 1 and fwdSteps(c.m, nxt.m) or St.N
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

local prevCi = nil

-- Seconds saved in this corner since learning started (baseline = avg of first 3 clean passes)
local function cornerGain(c)
  if c.baseN < 1 or c.bestT <= 0 then return nil end
  return c.baseSum / c.baseN - c.bestT
end

local function totalGain()
  local sum, n = 0, 0
  for _, c in ipairs(St.CORN) do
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
  if PAL.spl and PAL.splN == St.N and (#PAL.spl > 0 or now - (PAL.splAt or 0) < 10) then return PAL.spl end
  local out = {}
  local okS, sim = pcall(ac.getSim)
  local t = okS and sim and sim.lapSplits
  if t then
    local okN, n = pcall(function() return #t end)
    for i = 0, (okN and n or 0) do
      local okV, x = pcall(function() return t[i] end)
      if okV and type(x) == 'number' and x > 0.01 and x < 0.99 then out[#out + 1] = idx(math.floor(x * St.N) + 1) end
    end
  end
  PAL.spl, PAL.splN, PAL.splAt = out, St.N, now
  return out
end

-- Weight gained per sector crossed: two sectors passed cleanly confirm it, however many sectors there are
function LRN.sectorStep(nSplits) return math.min(0.5, 2 * (1 - LRN.W_APEX) / (nSplits + 1)) end

-- A checkpoint was passed cleanly: every pending update (except the corner being driven) gains weight.
function LRN.advance(except, step)
  local any = false
  for _, c in ipairs(St.CORN) do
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
  for _, c in ipairs(St.CORN) do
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
  if usingCar() and St.model.gearFor and p.minV < 1e8 then
    pcall(function()
      local vLine = PAL.apexSpeed(idx(c.m - c.zsOff))
      local gLine, rLine = St.model.gearFor(vLine)
      local gYou, rYou = St.model.gearFor(p.minV)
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
  if #St.CORN == 0 then prevCi = St.ci return end
  -- finish line crossed: what was learned this lap is confirmed
  if prevCi and prevCi > St.N * 0.9 and St.ci < St.N * 0.1 and LRN.confirmAll() then
    applyGM()
    computeProfile()
    saveLearning()
    setMsg('Lap complete: learning confirmed')
  end
  if prevCi then
    local d = fwdSteps(prevCi, St.ci)
    if d > 40 and d < St.N - 5 then St.pass = nil end
    -- a sector split crossed: pending updates gain weight
    local spl = LRN.splits()
    if #spl > 0 and d > 0 and d < 20 then
      for _, s in ipairs(spl) do
        local ds = fwdSteps(prevCi, s)
        if ds >= 1 and ds <= d then
          if LRN.advance(St.pass and St.pass.c, LRN.sectorStep(#spl)) then
            applyGM()
            computeProfile()
          end
          break
        end
      end
    end
  end
  prevCi = St.ci

  local inPit = field(car, 'isInPitlane') or field(car, 'isInPit')
  local z = ZONE[St.ci]
  if St.pass and z ~= St.pass.c.id then
    local c = St.pass.c
    local off = fwdSteps(c.m, St.ci)
    if St.pass.valid and off > 0 and off <= c.zeOff + 20 then evaluatePass(St.pass) end
    St.pass = nil
  end
  if not St.pass and z and not inPit then
    local c = St.CORN[z]
    local back = fwdSteps(St.ci, c.m)
    St.pass = { c = c, valid = back >= c.zsOff - 15 and St.v > 8, minV = 1e9, off = false, spin = false,
      timing = false, t = 0, rec = {}, vrec = {}, maxDev = 0 }
  end
  if St.pass then
    -- a car on track during this pass (it can appear mid-corner): no speed learning from it, the lateral line still learns
    if S.soloOnly and PAL.othersOnTrack() > 0 then St.pass.traffic = true end
    -- speed at every point of the zone (for the braking factor), and the apex: the provisional update
    local ka = fwdSteps(St.pass.c.m, St.ci)
    if ka > St.N / 2 then ka = ka - St.N end
    St.pass.vrec[ka] = St.v
    if ka >= 0 and not St.pass.apex then
      St.pass.apex = true
      if St.pass.valid and not St.pass.traffic and not (St.pass.off or St.pass.spin) and St.pass.minV < 1e8 then
        local changed = LRN.provisional(St.pass.c, St.pass)
        local adv = #LRN.splits() == 0 and LRN.advance(St.pass.c)   -- no sectors: the next apexes are the checkpoints
        if changed or adv then
          applyGM()
          computeProfile()
          if changed then setMsg(string.format('C%d: line updated (provisional)', St.pass.c.id)) end
        end
      end
    end
    -- record where you are relative to the AI line (lateral offset, metres)
    local pos = field(car, 'position')
    if pos then
      local k = fwdSteps(St.pass.c.m, St.ci)
      if k > St.N / 2 then k = k - St.N end
      local lat = (pos.x - P[St.ci].x) * SAX[St.ci] + (pos.z - P[St.ci].z) * SAZ[St.ci]
      St.pass.rec[k] = lat
      if St.pass.timing and math.abs(lat) > St.pass.maxDev then St.pass.maxDev = math.abs(lat) end
    end
    -- corner timer: starts at a fixed gate so every pass measures the same stretch
    local paused = field(ac.getSim(), 'isPaused')
    if St.pass.timing then
      if not paused then St.pass.t = St.pass.t + St.frameDt end
    elseif St.pass.valid and fwdSteps(St.ci, St.pass.c.m) <= St.pass.c.zsOff - 16 then
      St.pass.timing = true
      St.pass.t = 0
    end
    if St.v < St.pass.minV then St.pass.minV = St.v St.pass.gear = field(car, 'gear') end   -- the gear at the slowest point, for carline.log
    local wo = field(car, 'wheelsOutside')
    if type(wo) == 'number' and wo >= 4 then St.pass.off = true end
    if St.v > 11 then
      local look, vel = field(car, 'look'), field(car, 'velocity')
      if look and vel then
        local ll = math.sqrt(look.x * look.x + look.z * look.z)
        local vl = math.sqrt(vel.x * vel.x + vel.z * vel.z)
        if ll > 1e-3 and vl > 1e-3 then
          local cosA = (look.x * vel.x + look.z * vel.z) / (ll * vl)
          if cosA < 0.82 then St.pass.spin = true end
        end
      end
    end
    if inPit then St.pass.valid = false end
  end
end

---------------------------------------------------------------------------
-- Track build
---------------------------------------------------------------------------

-- Horizontal curvature (Menger, ~8 m window), smoothed
local function curvature(pts, out)
  local w = math.max(2, math.floor(8 / STEP + 0.5))
  local raw = {}
  for i = 1, St.N do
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
  for i = 1, St.N do
    local sum = 0
    for o = -w, w do sum = sum + raw[idx(i + o)] end
    out[i] = sum / (2 * w + 1)
  end
end

-- Builds the drawn line: AI line, replaced by your own line in corners where it won
applyLines = function()
  for i = 1, St.N do OFF[i] = 0 end
  for _, c in ipairs(St.CORN) do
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
  for i = 1, St.N do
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
  for i = 1, St.N do D[i] = math.max(0.1, (PE[idx(i + 1)] - PE[i]):length()) end
  curvature(PE, K)
  buildGeometry()
end

---------------------------------------------------------------------------
-- Track: the AI line, and the car-optimal line built from it
---------------------------------------------------------------------------

-- State shared with the rest of the app. line: car-optimal offsets from the AI line (nil = drawing the AI
-- line); stage: 'smooth' or 'refined'; hasSides: the track has edge data.
local opt = St.opt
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
  St.N = math.max(200, math.floor(len / STEP))

  local down = vec3(0, -1, 0)
  local spread = 0
  for i = 1, St.N do
    local p = ac.trackProgressToWorldCoordinate((i - 1) / St.N)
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
  for i = 1, St.N do
    local b = PA[idx(i + 1)]
    local dx, dz = b.x - PA[i].x, b.z - PA[i].z
    local lh = math.max(1e-4, math.sqrt(dx * dx + dz * dz))
    SAXA[i], SAZA[i] = dz / lh, -dx / lh
  end

  -- Slope of the road under every AI line point: how much higher it gets per metre going towards +x and +z (four
  -- rays, 1.5 m to each side along both world axes), averaged over 5 points so a bump or a kerb doesn't tilt
  -- the line. buildGeometry projects it on each point's own sideways direction, which gives the banking the
  -- strip has to follow (the line can point a few degrees off the AI line, so it is not measured across the AI
  -- line itself). The drawing uses it to lay the strip on the road instead of flat against the horizon.
  local function surfaceY(p)
    local ok, hit = pcall(physics.raycastTrack, p + vec3(0, 3, 0), down, 8)
    if ok and type(hit) == 'number' and hit >= 0 then return p.y + 3 - hit end
    return nil
  end
  local rgx, rgz = {}, {}
  for i = 1, St.N do
    local p = PA[i]
    local x1, x2 = surfaceY(p + vec3(-1.5, 0, 0)), surfaceY(p + vec3(1.5, 0, 0))
    local z1, z2 = surfaceY(p + vec3(0, 0, -1.5)), surfaceY(p + vec3(0, 0, 1.5))
    rgx[i] = (x1 and x2) and (x2 - x1) / 3 or 0
    rgz[i] = (z1 and z2) and (z2 - z1) / 3 or 0
  end
  PAL.gradX, PAL.gradZ = {}, {}
  for i = 1, St.N do
    local sx, sz = 0, 0
    for d = -2, 2 do sx, sz = sx + rgx[idx(i + d)], sz + rgz[idx(i + d)] end
    PAL.gradX[i], PAL.gradZ[i] = sx / 5, sz / 5
  end
end

-- Surface probe (Diagnostics tab). Every 30 m of track, casts rays down across the track and writes the physics
-- surface at each sideways offset (key, grip/dirt, '!' = not valid track) plus the rain numbers to probe.log.
-- Drive the same stretch dry and wet and compare: it shows whether the surface data differs where puddles gather
-- (it may not: water is a global number).
function PAL.surfaceProbe(car)
  if St.v < 10 or not PA[St.ci] then return end
  if PAL.probeAt and fwdSteps(PAL.probeAt, St.ci) < 15 then return end
  PAL.probeAt = St.ci
  if PAL.probeLib == nil then
    local okL, lib = pcall(require, 'shared/sim/surfaces')
    PAL.probeLib = okL and lib or false
  end
  local lib = PAL.probeLib
  if not lib then return end
  local down = vec3(0, -1, 0)
  local base, sx, sz = PA[St.ci], SAXA[St.ci], SAZA[St.ci]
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
  lines[#lines + 1] = string.format('%s #%d water %.2f wetness %.2f rain %.2f grip %.3f | %s', os.date('%H:%M:%S'), St.ci,
    f('rainWater'), f('rainWetness'), f('rainIntensity'), f('roadGrip'), table.concat(parts, ' | '))
  while #lines > 600 do table.remove(lines, 1) end
  local now = os.clock()
  if now - (PAL.probeSave or -99) > 10 then
    PAL.probeSave = now
    pcall(io.save, dataFolder() .. '/probe.log',
      'track ' .. tostring(baseKey) .. '  car ' .. tostring(St.carId) .. '\n' .. table.concat(lines, '\n') .. '\n')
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
      tostring(baseKey), tostring(St.carId), E.setting, S.edge, tostring(St.model and St.model.info.wetTyre),
      St.model and St.model.info.gripUsed and string.format('%.3f', St.model.info.gripUsed) or 'n/a'),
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
  if not (opt.hasSides and PAL.edgeP and PA[St.ci] and St.model) then return end
  if dt <= 0 or dt > 0.5 or field(ac.getSim(), 'isPaused') then return end
  local E = PAL.edgeT
  if E and E.setting ~= S.wetClear then PAL.edgeFlush(E) E = nil end     -- another setting: another file
  if not E then
    E = { setting = S.wetClear, start = os.date('%H%M%S'), bins = {}, laps = {}, lat = 0, sec = 0, wetSec = 0,
      lapSec = 0, lapSlip = 0, lapWater = 0, save = os.clock() }
    PAL.edgeT = E
  end
  local water = St.modelInputs and St.modelInputs.water or 0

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
  if not acc or not pos or St.v < 12 or (type(wo) == 'number' and wo > 0) then E.lat = 0 return end
  E.lat = E.lat + (math.abs(acc.x) * G - E.lat) * math.min(1, dt / 0.35)
  local cond = water >= 0.3 and 'wet' or (water < 0.05 and 'dry' or nil)
  if not cond or (field(car, 'brake') or 0) > 0.3 then return end
  local latG = E.lat / G
  if latG < PAL.LOAD_CUTS[1] then return end

  local o = (pos.x - PA[St.ci].x) * SAXA[St.ci] + (pos.z - PA[St.ci].z) * SAZA[St.ci]
  local clear = math.min(PAL.edgeP[St.ci] - o, PAL.edgeM[St.ci] + o) - (St.model.info.halfWidth or 1.0)
  local nd = 0
  local whs = car.wheels
  if whs then
    for i = 0, 3 do
      local x = whs[i] and whs[i].ndSlip
      if type(x) == 'number' and x > nd then nd = x end
    end
  end
  local pred = latAcc(St.v)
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
  local x = math.min(1, math.max(0, St.modelInputs and St.modelInputs.water or 0)) * 4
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
  for i = 1, St.N do
    local ok, s = pcall(ac.getTrackAISplineSides, (i - 1) / St.N)
    local l, r = 0, 0
    if ok and s then l, r = s.x or 0, s.y or 0 end
    raw[i] = { l, r }
    sumW[i] = l + r
  end
  table.sort(sumW)
  opt.hasSides = sumW[math.floor(St.N / 2)] >= 4
  if not opt.hasSides then 
    Log.write('info', 'track ' .. baseKey .. ': no edge data, using the AI line')
    return
  end

  local votes = 0
  for i = 1, St.N do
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
    baseKey, St.N, leftIsPlus and '+' or '-', votes))

  local half = (St.model and St.model.info.halfWidth or 1.0) + PAL.wetClearAt(wetStep)   -- centre to outer tyre edge + room
  PAL.edgeP, PAL.edgeM = {}, {}       -- room from the AI line to each edge, for the wet edge test
  for i = 1, St.N do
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
  for i = 1, St.N do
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
  St.pass = nil

  for i = 1, St.N do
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
  for i = 1, St.N do mx = mx + P[i].x mz = mz + P[i].z end
  mx, mz = mx / St.N, mz / St.N
  local sxx, szz, sxz = 0, 0, 0
  for i = 1, St.N do
    local dx, dz = P[i].x - mx, P[i].z - mz
    sxx, szz, sxz = sxx + dx * dx, szz + dz * dz, sxz + dx * dz
  end
  local atan2 = math.atan2 or math.atan
  local th = 0.5 * atan2(2 * sxz, sxx - szz)
  local cs, sn = math.cos(-th), math.sin(-th)
  St.mapMinX, St.mapMaxX, St.mapMinZ, St.mapMaxZ = 1e9, -1e9, 1e9, -1e9
  for i = 1, St.N do
    local dx, dz = P[i].x - mx, P[i].z - mz
    local rx, rz = dx * cs - dz * sn, dx * sn + dz * cs
    MX[i], MZ[i] = rx, rz
    if rx < St.mapMinX then St.mapMinX = rx end
    if rx > St.mapMaxX then St.mapMaxX = rx end
    if rz < St.mapMinZ then St.mapMinZ = rz end
    if rz > St.mapMaxZ then St.mapMaxZ = rz end
  end
  St.mapLayout = nil

  curvature(P, KA)
  for i = 1, St.N do K[i] = KA[i] end

  buildGeometry()
  computeProfile()
  profileBase()
  buildCorners()
  buildPalette()

  -- learning on the optimal line is kept apart from learning on the AI line, and learning on a wet road apart
  -- from the dry one: what a corner allows in the dry (carried speeds of up to x1.5, the best lap) says nothing
  -- about the rain, and with it applied the markers came far too late. Wet = a water step of 1 or more
  -- (PAL.wetCur, set by readSides just before); PAL.rewet builds the track again when that changes.
  St.saveKey = baseKey .. (offsets and '_opt' or '') .. ((PAL.wetCur and PAL.wetCur[1] >= 1) and '_wet' or '')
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
  for i = 1, St.N do t[i] = string.format('%.2f', n[i]) end
  writeFile(linePath(), 'N;' .. St.N .. ';' .. stage .. '\n' .. table.concat(t, ','))
end

local function loadLine()
  local text = readFile(linePath())
  if not text then return nil end
  local head, stage, body = text:match('^N;(%d+);?(%a*)%s*\n(.*)$')
  if tonumber(head) ~= St.N then return nil end
  local n = {}
  for num in body:gmatch('[^,%s]+') do n[#n + 1] = tonumber(num) or 0 end
  if #n ~= St.N then return nil end
  return n, stage ~= '' and stage or 'refined'
end
PAL.loadLine = loadLine      -- PAL.rewet is outside this block and needs it

-- Track and car limits for lineopt (plain tables, so they can go to a background worker)
local function optimizerInput(start)
  local px, pz, sx, sz, lo, hi = {}, {}, {}, {}, {}, {}
  for i = 1, St.N do
    px[i], pz[i], sx[i], sz[i], lo[i], hi[i] = PA[i].x, PA[i].z, SAXA[i], SAZA[i], LO[i], HI[i]
  end
  local lat, brk, acc = {}, {}, {}
  for i = 0, math.floor(VCAP) + 1 do
    lat[i + 1], brk[i + 1], acc[i + 1] = latAcc(i), brakeAcc(i), accelAt(i)
  end
  return { N = St.N, step = STEP, px = px, pz = pz, sx = sx, sz = sz, lo = lo, hi = hi,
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
      if err or type(data) ~= "table" or type(data.n) ~= "table" or #data.n ~= St.N then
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

  pcall(function() St.carId = ac.getCarID(0) end)
  loadCalibration()
  rebuildModel(ac.getCar(0), true)

  local trackId, layout = 'track', ''
  pcall(function() trackId = ac.getTrackID() end)
  pcall(function() layout = ac.getTrackLayout() or '' end)
  baseKey = sanitize(St.carId) .. '__' .. sanitize(trackId) .. (layout ~= '' and ('_' .. sanitize(layout)) or '')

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
  if not St.ready or not S.optimal or not PAL.wetCur then return end
  local now = os.clock()
  local step = PAL.wetStep()
  if PAL.wetKey(step) == PAL.wetCur[2] or now - (PAL.wetAt or -99) < 20 then return end
  PAL.wetAt = now
  Log.write('info', string.format('water level changed: line for step %d of 4 (%.2f m between the tyres and the edges)', step, PAL.wetClearAt(step)))
  opt.run, opt.running, opt.co = (opt.run or 0) + 1, false, nil      -- drop any tuning in progress: it was for the old limits
  readSides()
  opt.line, opt.stage = PAL.loadLine()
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
  local water = St.modelInputs and St.modelInputs.water or 0
  local live = PAL.live or 1
  if water < 0.02 or St.v < 15 then
    PAL.slipT, PAL.latHeld = 0, 0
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
  -- lateral g the car holds, filtered over 0.35 s like the calibration does (it lives in another block, so it
  -- can't be read from here); with a wheel off the track it doesn't count
  local acc, wo = field(car, 'acceleration'), field(car, 'wheelsOutside')
  if acc and not (type(wo) == 'number' and wo > 0) then
    PAL.latHeld = (PAL.latHeld or 0) + (math.abs(acc.x) * G - (PAL.latHeld or 0)) * math.min(1, dt / 0.35)
  else
    PAL.latHeld = 0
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
          St.v * 3.6, nd, PAL.live, now))
      end
    end
  else
    PAL.slipT = 0
    PAL.slipFree = (PAL.slipFree or 0) + dt
    if PAL.slipFree > 1.0 then PAL.slipArmed = true end   -- gripping again for a second: next slide counts
    local pred = latAcc(St.v)
    local ratio = pred > 1 and PAL.latHeld / pred or 0
    if ratio > 1.02 and nd < 1.2 then
      -- the car holds more lateral g than the model predicts and isn't sliding: it really can go that fast.
      -- The reward weighs more than a slide takes off: up to +10% per second against -5% per slide.
      PAL.live = math.min(1.3, live + math.min(0.10, (ratio - 1) * 0.8) * dt)
      local q = math.floor(PAL.live * 20 + 0.5) / 20
      if q > (PAL.liveLogged or 1) then
        PAL.liveLogged = q
        Log.write('info', string.format('grip bonus on a wet road at %.0f km/h (%.2f g held, %.2f g predicted): live grip x%.2f',
          St.v * 3.6, PAL.latHeld / G, pred / G, q))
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
    if ok then St.ready = true else St.err = Log.lastError or 'could not load the track' end
  end
  if not St.ready then return end

  -- conditions sample into carline.log every 5 s (only when something changed), to see what the game reports
  local nowC = os.clock()
  if nowC - (Log.condT or -100) > 5 then
    Log.condT = nowC
    pcall(function()
      local sim = ac.getSim()
      local function f(k, d) local x = sim[k] return type(x) == 'number' and string.format(d, x) or 'n/a' end
      Log.write('conditions', string.format('grip %s wetness %s water %s rain %s | model grip %s | sky %s night %.0f%% now %.1f | time %s',
        f('roadGrip', '%.3f'), f('rainWetness', '%.2f'), f('rainWater', '%.2f'), f('rainIntensity', '%.2f'),
        St.model and St.model.info.gripUsed and string.format('%.3f', St.model.info.gripUsed) or 'none',
        PAL.sky and string.format('%.4f', PAL.sky) or 'n/a', (PAL.night or 0) * 100, PAL.m or 0,
        type(sim.timeTotalSeconds) == 'number' and string.format('%02d:%02d', math.floor(sim.timeTotalSeconds / 3600) % 24,
          math.floor(sim.timeTotalSeconds / 60) % 60) or 'n/a'))
    end)
  end

  local car = ac.getCar(0)
  if not car then return end
  local sp = car.splinePosition or 0
  PAL.spf = sp * St.N + 1                       -- same, as a fractional point index
  St.ci = idx(math.floor(sp * St.N) + 1)
  St.v = (car.speedKmh or 0) / 3.6

  Log.guard('car data', function()
    -- learn the car's real acceleration at full throttle
    local gas, brk = field(car, 'gas') or 0, field(car, 'brake') or 0
    if vPrevAcc and St.frameDt > 0.001 then
      local a = (St.v - vPrevAcc) / St.frameDt
      if a > 25 or a < -60 then a = 0 St.accSmooth = 0 end   -- resets / teleports: ignore
      St.accSmooth = St.accSmooth + (a - St.accSmooth) * 0.15
      if gas > 0.95 and brk < 0.05 and St.v > 5 then
        local b = math.floor(St.v * 3.6 / 10)
        local cur = ACCL[b] or 0
        -- moves both ways, so one lucky run (slipstream, a downhill) can't stick for good. And never more than
        -- 15% over what the car's own data says, so a bad run can't push it far off.
        local nxt = cur + (St.accSmooth - cur) * 0.05
        if usingCar() then nxt = math.min(nxt, St.model.accel(St.v) * 1.15) end
        ACCL[b] = nxt
      end
    end
    vPrevAcc = St.v
    if St.v > St.vTopSeen then St.vTopSeen = St.v end
    trackCalibration(car, St.frameDt)
    pcall(PAL.trackSlip, car, St.frameDt)
    pcall(PAL.rewet)
    if S.probe then pcall(PAL.surfaceProbe, car) end
    if S.edgeLog then pcall(PAL.edgeTelemetry, car, St.frameDt) end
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
    if type(bl) == 'number' and bl > 10000 and (St.bestLapMs <= 0 or bl < St.bestLapMs) then
      St.bestLapMs = bl
      computeProfile()
      saveLearning()
    end
  end)
  if not Log.guard('learning', trackLearning, car) then St.pass = nil end
  if not Log.guard('line tuning', stepOptimizer) then opt.co, opt.running, opt.status = nil, false, 'error (see log)' end

  local dist = 0
  St.brakeIn = nil
  local maxSteps = math.floor(math.max(S.ahead, 600) / STEP)
  for o = 0, maxSteps do
    local j = idx(St.ci + o)
    if St.v > VP[j] then St.brakeIn = dist break end
    dist = dist + D[j]
  end

  local minV, minD, dd = 1e9, 0, 0
  for o = 1, math.floor(800 / STEP) do
    local j = idx(St.ci + o)
    dd = dd + D[j]
    if VT[j] < minV then minV, minD = VT[j], dd end
  end
  if minV < 250 / 3.6 then
    St.nextCornerKmh, St.nextCornerDist = minV * 3.6, minD
  else
    St.nextCornerKmh, St.nextCornerDist = nil, nil
  end

  -- one word per colour of the line just ahead of the car: CLEAR (green), READY (yellow to orange: a
  -- braking zone is coming), BRAKE (red: brake, as late as possible once you are on it)
  local ka = PAL.kAhead
  if ka then
    if ka >= math.floor(0.85 * PAL_STEPS) then
      St.hudText, St.hudColor = PAL.capAhead and 'SLOW DOWN' or 'BRAKE', C.red
    elseif ka > math.floor(0.38 * PAL_STEPS) then
      St.hudText = PAL.capAhead and 'SLOW DOWN' or 'READY'
      St.hudColor = ka >= math.floor(0.55 * PAL_STEPS) and C.orange or C.yellow
    else
      St.hudText, St.hudColor = 'CLEAR', C.green
    end
  elseif St.brakeIn == nil or St.brakeIn >= 200 then
    St.hudText, St.hudColor = 'CLEAR', C.green
  elseif St.brakeIn < 3 then
    St.hudText, St.hudColor = 'BRAKE', C.red
  elseif St.brakeIn < 60 then
    St.hudText, St.hudColor = 'READY', C.orange
  else
    St.hudText, St.hudColor = 'READY', C.yellow
  end
  if os.clock() < (PAL.slipUntil or 0) then St.hudText, St.hudColor = 'SLIP', C.red end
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
  St.frameDt = dt or 0.016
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
  q.y = BY[j] + SY[j] * s + FY[j] * fc + math.max(0, f) * sa
  q.z = BZ[j] + SZ[j] * s + FZ[j] * fc
end

-- Same as place, but with a plain height above the line point (h) and no tilt
local function placeAt(q, j, s, f, h)
  q.x = BX[j] + SX[j] * s + FX[j] * f
  q.y = BY[j] + SY[j] * s + FY[j] * f + h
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
      -- A storm at midday is as dark as a night sky (0.0096 against 0.0083 measured), so on its own the sky
      -- would call it night and the line would be drawn at night brightness, burnt to white. With water on the
      -- road and the clock saying it is day (10:00 to 15:00, the sun is up whatever the clouds do) the range
      -- moves down by up to a decade: only a much blacker sky counts as night. Any other hour is untouched, so
      -- a night with rain keeps its night brightness.
      local shift = 0
      local clock = field(sim, 'timeTotalSeconds')
      if type(clock) == 'number' then
        local hour = (clock / 3600) % 24
        local water = field(sim, 'rainWater')
        if hour >= 10 and hour <= 15 and type(water) == 'number' then shift = math.min(1, math.max(0, water * 5)) end
      end
      n = math.min(1, math.max(0, (-0.3 - shift - l) / 0.92))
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
  if not (usingCar() and St.model.gearFor) then return nil end
  local ok, g = pcall(St.model.gearFor, v, prev)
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
  local ease = 1 - math.exp(-St.frameDt * S.fallSpeed)   -- same smoothing at any frame rate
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
  local capV = usingCar() and St.model and St.model.vWetCap or nil
  local decel = math.max(1, S.brakeSafety * brakeAcc(St.v))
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
    local j = idx(St.ci + o)
    local r = St.v / VP[j]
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
        local brakeD = (St.v * St.v - runMin * runMin) / (2 * decel)
        local wet = 1 + 0.5 * ((St.modelInputs and St.modelInputs.water) or 0)
        warnDist = math.max(5, (brakeD * S.warnShare / 100 + St.v * 0.8) * wet)
        prevRed = false
        if o + 1 >= 0 and not capRun then nbp = nbp + 1 BP[nbp] = idx(St.ci + o + 1) BPD[nbp] = brakeD BPV[nbp] = PAL.apexSpeed(BP[nbp]) end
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

  local win = math.min(toO, math.max(1, math.ceil((10 + 0.25 * St.v) / STEP)))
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
    local j = idx(St.ci + o)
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
    local ke = 1 - math.exp(-St.frameDt * 12)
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
          local d = math.abs(((t - m.p + St.N / 2) % St.N) - St.N / 2)
          if d < 40 and (not hd or d < hd) then hit, hd = m, d end
        end
      end
      if hit then
        hit.used = true
        local d = ((t - hit.p + St.N / 2) % St.N) - St.N / 2
        hit.p = (hit.p + d * ke - 1) % St.N + 1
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
    drawMark(PAL.spf + S.markPrev / STEP, 1, PAL.gearFor(math.max(St.v, 15)))
  end
end

function draw3D()
  if not St.ready or not S.show then return end
  Log.guard('draw3D', drawLine3D)
end

end

---------------------------------------------------------------------------
-- Window
---------------------------------------------------------------------------

-- The window is in ui/core.lua and ui/tabs.lua. They read the shared state from St; these functions still live
-- in this file, so they are registered as hooks before the window modules load (a module cannot require this
-- file: the dependency only goes downwards).
St.hooks.applyLines = applyLines
St.hooks.buildShapes = buildShapes
St.hooks.buildPalette = buildPalette
St.hooks.buildGeometry = buildGeometry
St.hooks.computeProfile = computeProfile
St.hooks.recomputeAll = recomputeAll
St.hooks.applyGM = applyGM
St.hooks.brakeShift = brakeShift
St.hooks.saveLearning = saveLearning
St.hooks.resetCorners = resetCorners
St.hooks.cornerGain = cornerGain
St.hooks.totalGain = totalGain
St.hooks.aiVirtualTime = aiVirtualTime
St.hooks.readSides = readSides
St.hooks.finishTrack = finishTrack
St.hooks.startOptimizer = startOptimizer

local Tabs = require('ui/tabs')

function windowHud(dt) Log.guard('HUD window', Tabs.hudWindow) end
function windowMain(dt) Log.guard('main window', Tabs.mainWindow) end
