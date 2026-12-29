-- Car model for CarLine: how hard the car can corner, brake and accelerate at every speed,
-- computed from the car's own data files (the same ones the game's physics uses).
--
--   tyres.ini        friction of the selected compound and how it drops with load
--   car.ini          mass (plus fuel)
--   suspensions.ini  weight distribution, wheelbase, track width, CG height
--   aero.ini         downforce and drag of every wing at its angle (setup angle if known)
--   brakes.ini       brake torque and bias
--   electronics.ini  ABS
--   drivetrain.ini, engine.ini, power.lut   traction, gears, torque, turbo
--
-- Works in CSP and in tools\harness.lua (tests outside the game): everything comes through `src`:
--   src.ini(name) -> object with :get(section, key, default) and :tryGetLut(section, key), or nil
--   src.lut(name) -> object with :get(x), or nil

local M = {}

local G = 9.81
M.TABLE_STEP = 1           -- m/s between table entries
M.TABLE_MAX = 120          -- m/s (432 km/h)

-- How much of the tyres' peak friction a real lap uses (slip, camber, combined grip, imperfect balance).
-- Calibration in the app corrects this per car from what the car actually does.
M.LAT_EFF = 0.92
M.BRAKE_EFF = 0.95
M.DRIVE_EFF = 0.90         -- engine torque reaching the wheels
M.ROLLING = 0.012          -- rolling resistance coefficient

local function num(ini, section, key, default)
  if not ini then return default end
  local ok, v = pcall(function() return ini:get(section, key, default) end)
  if ok and type(v) == 'number' then return v end
  return default
end

local function list(ini, section, key)
  if not ini then return nil end
  local ok, v = pcall(function() return ini:get(section, key, nil) end)
  if ok and type(v) == 'table' and #v > 0 then return v end
  if ok and type(v) == 'string' and v ~= '' then
    local t = {}
    for part in v:gmatch('[^,]+') do t[#t + 1] = part end
    return t
  end
  return nil
end

local function str(ini, section, key)
  local t = list(ini, section, key)
  if not t then return nil end
  local s = tostring(t[1]):gsub('^%s+', ''):gsub('%s+$', '')
  if s == '' then return nil end
  return s
end

local function hasSection(ini, section)
  if not ini then return false end
  if ini.sections then return ini.sections[section] ~= nil end
  return num(ini, section, 'CHORD', -12345) ~= -12345 or str(ini, section, 'NAME') ~= nil
end

local function lutOf(ini, section, key)
  if not ini or not ini.tryGetLut then return nil end
  local ok, lut = pcall(function() return ini:tryGetLut(section, key) end)
  if ok then return lut end
  return nil
end

local function lutGet(lut, x, default)
  if not lut then return default end
  local ok, v = pcall(function() return lut:get(x) end)
  if ok and type(v) == 'number' and v == v then return v end
  return default
end

-- Peak of a LUT over a range (used for ground-height multipliers: the car runs near the best height)
local function lutPeak(lut, from, to, steps)
  local best = nil
  for i = 0, steps do
    local v = lutGet(lut, from + (to - from) * i / steps, nil)
    if v and (not best or v > best) then best = v end
  end
  return best
end

local function clamp(x, a, b) if x < a then return a elseif x > b then return b end return x end

---------------------------------------------------------------------------
-- Tyres: friction coefficient as a function of load (AC's load sensitivity)
---------------------------------------------------------------------------

local function tyreAxle(ini, section)
  local t = {
    radius = num(ini, section, 'RADIUS', 0.32),
    width = num(ini, section, 'WIDTH', 0.25),
    name = str(ini, section, 'NAME') or section,
  }
  local fz0 = num(ini, section, 'FZ0', 0)
  local dyRef, dxRef = num(ini, section, 'DY_REF', 0), num(ini, section, 'DX_REF', 0)
  if dyRef > 0 and fz0 > 0 then
    local lsy, lsx = num(ini, section, 'LS_EXPY', 0.8), num(ini, section, 'LS_EXPX', 0.8)
    t.muY = function(fz) return dyRef * (math.max(fz, 50) / fz0) ^ (lsy - 1) end
    t.muX = function(fz) return (dxRef > 0 and dxRef or dyRef) * (math.max(fz, 50) / fz0) ^ (lsx - 1) end
  else
    -- old tyre format: linear drop per kN
    local dy0, dy1 = num(ini, section, 'DY0', 1.2), num(ini, section, 'DY1', 0)
    local dx0, dx1 = num(ini, section, 'DX0', dy0), num(ini, section, 'DX1', dy1)
    t.muY = function(fz) return math.max(0.3, dy0 + dy1 * fz / 1000) end
    t.muX = function(fz) return math.max(0.3, dx0 + dx1 * fz / 1000) end
  end
  return t
end

---------------------------------------------------------------------------
-- Cars whose data can't be read (protected data.acd): grip as g0 + k * v^2, in g (tyres + downforce), for cornering and
-- for braking. It starts from what cars of the same kind do and is fitted to what the car is seen doing.
---------------------------------------------------------------------------

-- The low side (20th percentile) of 203 cars with readable data, by kind; GT3 braking from sessions with URD cars.
M.CDA_MIN = 0.30      -- m^2: less drag than this in a car's data means it was not understood
M.KINDS = {
  top         = { lat = { 1.60, 0.00025 }, brk = { 1.60, 0.00030 }, vTop = 330 },   -- formula cars and prototypes
  gt3         = { lat = { 1.41, 0.00012 }, brk = { 1.30, 0.00012 }, vTop = 285 },
  gt4         = { lat = { 1.25, 0.00005 }, brk = { 1.30, 0.00005 }, vTop = 260 },
  race        = { lat = { 1.28, 0.00002 }, brk = { 1.30, 0.00003 }, vTop = 270 },
  raceOld     = { lat = { 1.07, 0 },       brk = { 1.00, 0 },       vTop = 260 },
  street      = { lat = { 1.08, 0 },       brk = { 1.10, 0 },       vTop = 250 },
  streetOld   = { lat = { 0.93, 0 },       brk = { 0.90, 0 },       vTop = 200 },
}

-- Kind, mass, power and top speed from the car's public description (ui_car.json) and its folder name
function M.describe(text, carId)
  text = (text or ''):lower()
  local function str(key) return text:match('"' .. key .. '"%s*:%s*"([^"]*)"') or '' end
  local function spec(key, lo, hi)
    local x = tonumber((str(key):gsub(',', ''):match('%d+%.?%d*')))
    return x and x >= lo and x <= hi and x or nil
  end
  local tags = text:match('"tags"%s*:%s*%[([^%]]*)') or ''
  local year = tonumber(text:match('"year"%s*:%s*"?(%d%d%d%d)')) or 0
  local names = ' ' .. tags .. ' ' .. str('name') .. ' ' .. (carId or ''):lower()
  local function has(list) for _, w in ipairs(list) do if names:find(w, 1, true) then return true end end return false end
  local old = tags:find('vintage', 1, true) or tags:find('historic', 1, true) or (year > 0 and year < 1990)
  local kind
  if str('class') == 'race' then
    if old then kind = 'raceOld'
    elseif has({ 'gt3', 'gte', 'egt', 'gtd', 'gt2', 'gtm' }) then kind = 'gt3'
    elseif has({ 'gt4' }) then kind = 'gt4'
    elseif has({ 'singleseater', 'lmp', 'lmdh', 'lmh', 'hypercar', 'prototype', 'formula', 'single seater', 'single-seater', 'open wheel', 'open-wheel', ' f1 2', 'f1_2', 'fh2' }) then kind = 'top'
    else kind = 'race' end
  else
    kind = old and 'streetOld' or 'street'
  end
  return { kind = kind, mass = spec('weight', 300, 4000), bhp = spec('bhp', 30, 2500), vTop = spec('topspeed', 100, 450) }
end

-- Fits { g0, k } to obs = { { v (m/s), g }, ... }, starting from prior. What is seen in one corner moves the whole curve,
-- each part as far as the data tells tyres from downforce. A reading far above the rest (kerb, bump) counts little, and
-- one below the prior says nothing (the driver was not at the limit).
-- Grip a protected car starts from, {g0, k}: that of its kind, with the downforce the game reports for this very car if
-- known. 0.75: tyres grip less the more they are loaded (readable GT3 cars gain about that much of it).
function M.withAero(base, cla, mass)
  if not cla or not mass then return base end
  local k = 0.75 * base[1] * 0.5 * 1.2 * cla / (mass * G)
  return { base[1], clamp(k, base[2] * 0.5, math.max(base[2] * 2, 0.00005)) }
end

-- Downforce and drag a car of this kind has, for one whose data was read but not its wings (the inverse of withAero).
-- nil for kinds with next to none. The drag that goes with it: 0.55 + 0.2 ClA.
function M.kindAero(kind, mass, front)
  local lat = (M.KINDS[kind] or M.KINDS.street).lat
  if lat[2] < 0.00004 or not mass then return nil end
  local cla = clamp(lat[2] * mass * G / (0.75 * lat[1] * 0.5 * 1.2), 0, 5)
  return { cla = cla, cda = 0.55 + 0.2 * cla, front = front or 0.5, mass = mass }
end

function M.fitGrip(prior, obs)
  local V2 = 2500          -- (50 m/s)^2: puts k on the scale of g0
  local a0, b0 = prior[1], prior[2] * V2
  local a, b = a0, b0
  if #obs == 0 then return { a0, prior[2] } end
  for _ = 1, 12 do
    local LA, LB = 0.4, 1.5       -- how much the prior weighs, in readings
    local saa, sab, sbb, sa, sb = LA, 0, LB, 0, 0
    for _, o in ipairs(obs) do
      local x = o[1] * o[1] / V2
      local y = math.max(0, o[2] - a0 - b0 * x)
      local r = y - (a - a0) - (b - b0) * x
      local w = y <= 0 and 0.3 or r > 0.12 and 0.12 / r or 1      -- under the prior it says little: the car was hardly at its limit
      saa, sab, sbb = saa + w, sab + w * x, sbb + w * x * x
      sa, sb = sa + w * y, sb + w * x * y
    end
    local det = saa * sbb - sab * sab
    a, b = a0 + (sa * sbb - sb * sab) / det, b0 + (sb * saa - sa * sab) / det
  end
  -- never under the prior, at any speed up to 100 m/s, and never over 2.2 times it
  if a < a0 then a = a0 end
  if b < b0 then b = b0 end
  return { math.min(a, a0 * 2.2), math.min(b, (a0 * 1.2 + b0 * 2.2)) / V2 }
end

---------------------------------------------------------------------------
-- Building
---------------------------------------------------------------------------

-- opts (all optional, live values from the game when available):
--   compound     tyre compound index
--   mass         current total mass, kg (otherwise TOTALMASS + fuel)
--   fuel         litres, used when mass is not given
--   wingAngles   { [wingIndex] = degrees } from the current setup
--   brakeBias    front share 0..1
--   abs          true/false (otherwise from electronics.ini)
--   roadGrip     track grip 0..1
--   airDensity   kg/m^3
--   protected    for a car whose data can't be read: { kind, mass, bhp, vTop (km/h), lat = { g0, k }, brk = { g0, k } }
function M.build(src, opts)
  opts = opts or {}
  local tyres = src.ini('tyres.ini')
  local car = src.ini('car.ini')
  local susp = src.ini('suspensions.ini')
  -- Cars whose data.acd the game can't hand to apps (some protected mods): grip from the kind of car and from what it
  -- is seen doing (M.KINDS, M.fitGrip) instead of from its data.
  local generic = not tyres or not car
  local prot, kind = nil, nil
  if generic then
    tyres, car, susp = nil, nil, nil
    prot = opts.protected or { kind = 'street' }
    kind = M.KINDS[prot.kind] or M.KINDS.street
  end
  local aero = not generic and src.ini('aero.ini') or nil
  local brakes = src.ini('brakes.ini')
  local elec = src.ini('electronics.ini')
  local drive = src.ini('drivetrain.ini')
  local engine = src.ini('engine.ini')

  local m = { info = { generic = generic, kind = prot and prot.kind } }
  local info = m.info

  -- mass
  local fuel = opts.fuel or num(car, 'FUEL', 'FUEL', 30)
  local mass = opts.mass
  if generic and prot.mass then mass = prot.mass + 75 + fuel * 0.75 end
  if not mass or mass < 100 then mass = num(car, 'BASIC', 'TOTALMASS', 1200) + fuel * 0.75 end
  info.mass = mass

  -- tyres
  local compound = opts.compound
  if compound == nil then compound = math.floor(num(tyres, 'COMPOUND_DEFAULT', 'INDEX', 0)) end
  local suffix = compound > 0 and ('_' .. compound) or ''
  if not hasSection(tyres, 'FRONT' .. suffix) and tyres and tyres.sections then suffix = '' end
  local tf, tr = tyreAxle(tyres, 'FRONT' .. suffix), tyreAxle(tyres, 'REAR' .. suffix)
  if generic then tf.name, tr.name = 'protected (' .. tostring(prot.kind) .. ')', 'protected' end
  info.compound = tf.name
  -- road grip, less the water on the road: a rain/wet/inter compound keeps most of its grip, slicks lose it
  local nm = (tf.name or ''):lower()
  info.wetTyre = nm:find('wet') ~= nil or nm:find('rain') ~= nil or nm:find('inter') ~= nil
  local wetCut = (opts.wetLoss or 0) * (opts.water or 0) * (info.wetTyre and 0.25 or 1)
  -- tyre state: the game's temperature grip multiplier (opts.tyreTemp) and the car's own wear curve at the distance the
  -- tyres have done (opts.tyreKm; WEAR_CURVE is in percent of grip, front and rear averaged)
  local function wearAt(sec, km)
    local v = lutGet(lutOf(tyres, sec, 'WEAR_CURVE'), km or 0, nil)
    if not v then return 1 end
    if v > 2 then v = v / 100 end
    return clamp(v, 0.5, 1.05)
  end
  local wear = (wearAt('FRONT' .. suffix, opts.tyreKm) + wearAt('REAR' .. suffix, opts.tyreKm)) / 2
  local tyreF = clamp(opts.tyreTemp or 1, 0.5, 1.1) * wear
  info.tyreTemp, info.tyreWear = clamp(opts.tyreTemp or 1, 0.5, 1.1), wear
  local grip = clamp((opts.roadGrip or 1) * (1 - wetCut) * clamp(opts.live or 1, 0.6, 1.3) * tyreF, 0.3, 1.1)
  info.gripUsed = grip
  -- Extra losses with water on the road, both zero on a dry road so nothing changes in good conditions:
-- cornering loses more than braking, and grip falls with speed because the tyre starts riding on the water
-- (aquaplaning). The speed where that starts is the classic one for a rolling tyre, 9*sqrt(tyre pressure in
-- psi) knots (about 85 km/h at 26 psi), pushed up the less water there is and with a grooved wet tyre. More
-- downforce adds load (more friction force) but doesn't stop the water wedge, so it isn't in this.
-- Past that speed the grip loss grows (full at 1.3x the speed), and the same speed gives a top speed for
-- the straights on the wet road (vWetCap): above it the line has to turn red.
local wetTyreK = info.wetTyre and 0.25 or 1
local wetScale = (opts.wetLoss or 0) / 0.8 * (opts.water or 0) * wetTyreK
local pPsi = num(tyres, 'FRONT' .. suffix, 'PRESSURE_IDEAL', 26)
if pPsi < 10 then pPsi = 26 end
local wWater = clamp(opts.water or 0, 0, 1)
local vHydro = 9 * math.sqrt(pPsi) * 0.5144 * (info.wetTyre and 1.25 or 1) * (1 + 4 * (1 - wWater) ^ 2)
info.vHydro = vHydro
if wWater > 0.02 and (opts.wetLoss or 0) > 0 then m.vWetCap = 1.3 * vHydro end
local function wetSpeed(v, k)
  if wetScale <= 0 then return 1 end
  local s = clamp((v / vHydro - 0.6) / 0.7, 0, 1)
  s = s * s * (3 - 2 * s)
  return 1 - 0.25 * wetScale * s * k
end
local latWet = 1 - 0.25 * wetCut      -- extra loss in corners on top of the common one
  -- every compound of the car, to see how the data defines the wet ones
  local compNames = {}
  for n = 0, 8 do
    local sec = n == 0 and 'FRONT' or ('FRONT_' .. n)
    if hasSection(tyres, sec) then
      local a = tyreAxle(tyres, sec)
      compNames[#compNames + 1] = string.format('%d=%s mu %.2f', n, tostring(a.name), a.muY(mass * G * 0.5 / 2))
    end
  end
  info.compounds = table.concat(compNames, '; ')

  -- geometry
  local cg = clamp(num(susp, 'BASIC', 'CG_LOCATION', 0.5), 0.25, 0.75)    -- front weight fraction
  local L = clamp(num(susp, 'BASIC', 'WHEELBASE', 2.6), 1.5, 4.5)
  local trackF = clamp(num(susp, 'FRONT', 'TRACK', 1.55), 1.0, 2.2)
  local trackR = clamp(num(susp, 'REAR', 'TRACK', 1.55), 1.0, 2.2)
  local hF = tf.radius - num(susp, 'FRONT', 'BASEY', 0)
  local hR = tr.radius - num(susp, 'REAR', 'BASEY', 0)
  local h = clamp((hF + hR) / 2, 0.15, 0.9)
  info.cg, info.h = cg, h
  info.halfWidth = math.max(trackF, trackR) / 2 + math.max(tf.width, tr.width) / 2   -- centre to outer tyre edge

  -- aero: lift (downforce, positive) and drag areas
  local claF, claR, cda = 0, 0, 0
  local b = L * cg          -- CoG to rear axle
  if aero then
    for i = 0, 30 do
      local sec = 'WING_' .. i
      local chord = num(aero, sec, 'CHORD', -1)
      if chord < 0 then
        if i > 0 then break end
      else
        local area = chord * num(aero, sec, 'SPAN', 0)
        local angle = (opts.wingAngles and opts.wingAngles[i]) or num(aero, sec, 'ANGLE', 0)
        local cl = lutGet(lutOf(aero, sec, 'LUT_AOA_CL'), angle, 0) * num(aero, sec, 'CL_GAIN', 1)
        local cd = lutGet(lutOf(aero, sec, 'LUT_AOA_CD'), angle, 0) * num(aero, sec, 'CD_GAIN', 1)
        local ghLut = lutOf(aero, sec, 'LUT_GH_CL')
        if ghLut then
          local peak = lutPeak(ghLut, 0, 0.25, 50)
          if peak and peak > 0 and peak < 1 then cl = cl * peak end
        end
        local pos = list(aero, sec, 'POSITION')
        local z = pos and tonumber(pos[3]) or 0
        local frontShare = clamp((b + z) / L, -0.5, 1.5)
        claF = claF + cl * area * frontShare
        claR = claR + cl * area * (1 - frontShare)
        cda = cda + cd * area
      end
    end
  end
  -- The file comes first. If it gives a drag no car has (203 cars checked: 0.46 to 1.41 m^2), its wings were not
  -- understood (rss_gtm_furiano_96_v6: -0.05, and 432 km/h of top speed) and what the game reports while driving is used.
  info.fileCla, info.fileCda = claF + claR, cda
  info.aeroBad = not generic and cda < M.CDA_MIN
  if info.aeroBad and opts.aeroLive then
    local a = opts.aeroLive
    claF, claR, cda = a.cla * a.front, a.cla * (1 - a.front), a.cda
    info.aeroLive = true
  end
  info.claF, info.claR, info.cda = claF, claR, cda
  local rho = opts.airDensity or 1.225

  -- brakes
  local brakeT = num(brakes, 'DATA', 'MAX_TORQUE', 1500)
  local bias = clamp(opts.brakeBias or num(brakes, 'DATA', 'FRONT_SHARE', 0.6), 0.3, 0.9)
  local capF = 2 * brakeT * bias / tf.radius          -- torque is per wheel
  local capR = 2 * brakeT * (1 - bias) / tr.radius
  local abs = opts.abs
  if abs == nil then abs = num(elec, 'ABS', 'PRESENT', 0) > 0 end
  info.abs, info.bias = abs, bias

  -- drivetrain
  local driveType = (str(drive, 'TRACTION', 'TYPE') or 'RWD'):upper()
  local gears = {}
  for g = 1, math.floor(num(drive, 'GEARS', 'COUNT', 0)) do
    local r = num(drive, 'GEARS', 'GEAR_' .. g, 0)
    if r > 0 then gears[#gears + 1] = r end
  end
  local final = num(drive, 'GEARS', 'FINAL', 4)
  local limiter = num(engine, 'ENGINE_DATA', 'LIMITER', 0)
  local power = src.lut('power.lut')
  local boost = 0
  for t = 0, 5 do
    local mb = num(engine, 'TURBO_' .. t, 'MAX_BOOST', -1)
    if mb < 0 then break end
    local wg = num(engine, 'TURBO_' .. t, 'WASTEGATE', 0)
    boost = boost + ((wg > 0 and wg < mb) and wg or mb)
  end
  if limiter <= 0 and power then
    local lo, hi = power:bounds()
    limiter = hi and hi.x or 7000
  end
  info.drive = driveType
  local driveR = driveType == 'FWD' and tf.radius or tr.radius

  local function axleLoads(v)
    local q = 0.5 * rho * v * v
    return mass * G * cg + q * claF, mass * G * (1 - cg) + q * claR, q * cda
  end

  -- sum of mu*Fz over the two wheels of an axle with a load transfer between them
  local function axleForce(mu, axleFz, transfer)
    local l, r = axleFz / 2 + transfer, axleFz / 2 - transfer
    if r < 0 then l, r = axleFz, 0 end
    return mu(l) * l + (r > 0 and mu(r) * r or 0)
  end

  local gLat, gBrk = prot and (prot.lat or kind.lat), prot and (prot.brk or kind.brk)
  local function lateral(v)
    if generic then return (gLat[1] + gLat[2] * v * v) * G * grip * latWet * wetSpeed(v, 1) end
    local fzF, fzR = axleLoads(v)
    local ay = 1.2 * G
    for _ = 1, 8 do
      local dF = mass * ay * h / trackF * cg
      local dR = mass * ay * h / trackR * (1 - cg)
      local fy = axleForce(tf.muY, fzF, dF) + axleForce(tr.muY, fzR, dR)
      ay = fy * grip * latWet * wetSpeed(v, 1) * M.LAT_EFF / mass
    end
    return ay
  end

  local function braking(v)
    if generic then return (gBrk[1] + gBrk[2] * v * v) * G * grip * wetSpeed(v, 0.5) end
    local fzF0, fzR0, drag = axleLoads(v)
    local ax = 1.0 * G
    -- a third of the way per step: without ABS, a car limited by its rear axle jumped between two values and ended on
    -- either of them (up to 70% off)
    for _ = 1, 40 do
      local shift = mass * ax * h / L
      local fzF, fzR = fzF0 + shift, math.max(0, fzR0 - shift)
      local fxF = 2 * tf.muX(fzF / 2) * (fzF / 2) * grip * wetSpeed(v, 0.5)
      local fxR = fzR > 0 and 2 * tr.muX(fzR / 2) * (fzR / 2) * grip * wetSpeed(v, 0.5) or 0
      local total
      if abs then
        total = math.min(fxF, capF) + math.min(fxR, capR)
      else
        -- without ABS the bias decides which axle locks first
        local share = capF / (capF + capR)
        total = math.min(fxF / share, fxR / (1 - share), capF + capR)
      end
      ax = ax + 0.3 * ((total * M.BRAKE_EFF + drag) / mass + M.ROLLING * G - ax)
    end
    return ax
  end

  local function accel(v)
    if generic then
      -- power over speed, up to what two driven tyres put down, less a drag that stops it at the top speed
      local vt = (prot.vTop or kind.vTop) / 3.6
      local trac = 0.55 * gLat[1] * G * grip
      if not prot.bhp then return trac * (1 - (v / vt) ^ 2) end
      local p = prot.bhp * 745.7 * 0.85 / mass
      return math.min(trac, p / math.max(v, 1)) - p / vt * (v / vt) ^ 2
    end
    local fzF0, fzR0, drag = axleLoads(v)
    local fDrive = 0
    if power and #gears > 0 then
      local wheelRpm = v / driveR * 60 / (2 * math.pi)
      for _, r in ipairs(gears) do
        local rpm = wheelRpm * r * final
        if rpm <= limiter * 1.01 then
          rpm = math.max(rpm, limiter * 0.55)     -- launch: clutch slip keeps revs up
          local torque = lutGet(power, rpm, 0) * (1 + boost)
          local f = torque * r * final * M.DRIVE_EFF / driveR
          if f > fDrive then fDrive = f end
        end
      end
    else
      fDrive = mass * 0.6 * G
    end
    -- traction: weight moves to the rear when accelerating
    local a = fDrive / mass
    for _ = 1, 4 do
      local shift = mass * a * h / L
      local fzF, fzR = math.max(0, fzF0 - shift), fzR0 + shift
      local trac
      if driveType == 'FWD' then trac = 2 * tf.muX(fzF / 2) * (fzF / 2)
      elseif driveType:sub(1, 3) == 'AWD' then      -- AWD2 too trac = 2 * tf.muX(fzF / 2) * (fzF / 2) + 2 * tr.muX(fzR / 2) * (fzR / 2)
      else trac = 2 * tr.muX(fzR / 2) * (fzR / 2) end
      a = (math.min(fDrive, trac * grip * M.BRAKE_EFF) - drag) / mass - M.ROLLING * G
    end
    return a
  end

  -- tables per speed
  local LAT, BRK, ACC = {}, {}, {}
  local n = math.floor(M.TABLE_MAX / M.TABLE_STEP)
  local vTop = nil
  for i = 0, n do
    local v = i * M.TABLE_STEP
    LAT[i], BRK[i], ACC[i] = lateral(v), braking(v), accel(v)
    if not vTop and i > 5 and ACC[i] <= 0 then
      local a0 = ACC[i - 1]
      vTop = (i - 1 + a0 / math.max(1e-6, a0 - ACC[i])) * M.TABLE_STEP
    end
  end
  m.vTop = vTop or M.TABLE_MAX

  local function lookup(t, v)
    local x = clamp(v, 0, M.TABLE_MAX) / M.TABLE_STEP
    local i = math.floor(x)
    if i >= n then return t[n] end
    local f = x - i
    return t[i] + (t[i + 1] - t[i]) * f
  end
  -- Gear for a corner whose slowest point is at speed v: the highest one that still pulls hard out of it. A gear
  -- counts if its drive force at that speed is at least GEAR_PULL (75%) of what the best gear gives, capped by what
  -- the tyres can put down (so on a traction-limited exit a taller gear is as good as a low one) and the engine is
  -- under the limiter. Before, it asked for 85% of peak power, which sent the car a gear lower than a driver needs
  -- (2nd for a corner that 3rd takes flat out). If no gear is under the limiter, the top one.
  -- prev, if given, is the gear shown before: it is kept while it stays within GEAR_KEEP (65%), so a corner right
  -- on the edge between two gears doesn't flip each time its speed moves a little.
  -- Returns the gear (1 = first) and its revs, or nil.
  M.GEAR_PULL, M.GEAR_KEEP = 0.75, 0.65
  local function gearForce(g, wheelRpm)
    local rpm = wheelRpm * gears[g] * final
    local torque = lutGet(power, rpm, 0) * (1 + boost)   -- the real revs: accel()'s launch clutch slip isn't a gear choice
    return torque * gears[g] * final * M.DRIVE_EFF / driveR, rpm
  end
  m.gearFor = function(v, prev)
    if not power or #gears == 0 then return nil end
    local wheelRpm = v / driveR * 60 / (2 * math.pi)
    -- the most force the tyres can put down at this speed, and the most any gear under the limiter gives
    local _, _, drag = axleLoads(v)
    local fCap = (accel(v) + M.ROLLING * G) * mass + drag
    local fBest = 0
    for g = 1, #gears do
      local f, rpm = gearForce(g, wheelRpm)
      if rpm <= limiter * 0.97 and f > fBest then fBest = f end
    end
    fBest = math.min(fBest, fCap)
    if fBest <= 0 then return #gears, wheelRpm * gears[#gears] * final end
    local function usable(g)
      local f, rpm = gearForce(g, wheelRpm)
      if rpm > limiter * 0.97 then return nil end
      return math.min(f, fBest) / fBest, rpm
    end
    local pick, loose
    for g = #gears, 1, -1 do
      local share, rpm = usable(g)
      if share then
        if not pick and share >= M.GEAR_PULL then pick = g end
        if not loose and share >= M.GEAR_KEEP then loose = g end
        if pick and loose then break end
      end
    end
    if prev and pick and loose and prev <= loose and prev >= pick and gears[prev] then
      local share = usable(prev)
      if share and share >= M.GEAR_KEEP then pick = prev end
    end
    if pick then
      local _, rpm = gearForce(pick, wheelRpm)
      return pick, rpm
    end
    -- nothing pulls enough (very slow, or no gear under the limiter): the one under the limiter that pulls most
    local best, bestShare = nil, 0
    for g = #gears, 1, -1 do
      local share = usable(g)
      if share and share > bestShare then best, bestShare = g, share end
    end
    if best then local _, rpm = gearForce(best, wheelRpm) return best, rpm end
    return #gears, wheelRpm * gears[#gears] * final          -- faster than the top gear's limiter
  end
  m.lat = function(v) return lookup(LAT, v) end
  m.brake = function(v) return lookup(BRK, v) end
  m.accel = function(v) return math.max(0.2, lookup(ACC, v)) end

  if generic then info.latFit, info.brkFit = gLat, gBrk end
  info.muF = generic and gLat[1] or tf.muY(mass * G * cg / 2)
  info.muR = generic and gLat[1] or tr.muY(mass * G * (1 - cg) / 2)
  return m
end

return M
