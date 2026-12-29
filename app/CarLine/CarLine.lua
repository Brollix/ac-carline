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

-- Calibration ratio at speed v (>= 1): how much more than the model the car was seen doing at that speed, kept per
-- 10 km/h bucket t[b] (bucket b is centred at b + 0.5). Between two seen buckets it is interpolated; next to a single
-- one it fades to the base at the next bucket centre. The base, for speeds the car was never seen at, is half of what it
-- typically does over the model (the median of the seen buckets, once there are four), else 1. A flat factor for every speed
-- (what this used to be) took a high-speed reading and applied it to slow corners: 2 g of lateral grip at 60 km/h.
PAL.calBases = setmetatable({}, { __mode = 'k' })     -- cleared when a bucket changes
local function calBase(t)
  local b = PAL.calBases[t]
  if b then return b end
  local r = {}
  for _, x in pairs(t) do r[#r + 1] = x end
  table.sort(r)
  b = #r >= 4 and 1 + (r[math.floor((#r + 1) / 2)] - 1) * 0.5 or 1
  PAL.calBases[t] = b
  return b
end

function PAL.calRatio(t, v)
  if not t then return 1 end
  local base = calBase(t)
  local u = v * 3.6 / 10 - 0.5
  local i = math.floor(u)
  local f = u - i
  local ra, rb = t[i], t[i + 1]
  if St.model.info.aeroBad then
    -- its downforce is a guess, so what it lacks grows with speed: over the speeds seen (or where the braking was only
    -- starting) it gets nearly what was seen a bit slower
    local lo = 1
    for j = math.max(0, i - 8), i do if t[j] and t[j] > lo then lo = t[j] end end
    lo = 1 + (lo - 1) * 0.9
    base, ra, rb = math.max(base, lo), ra and math.max(ra, lo), rb and math.max(rb, lo)
  end
  if ra and rb then return ra + (rb - ra) * f end
  if ra then return base + (ra - base) * (1 - f) end
  if rb then return base + (rb - base) * f end
  return base
end

-- Max lateral acceleration (m/s^2) at a speed
local function latAcc(v)
  if usingCar() then return St.model.lat(v) * S.gripMult * PAL.calRatio(CAL.latB, v) end
  return S.gripG * G + AERO_C * S.aero * v * v
end

-- Max braking deceleration (m/s^2) at a speed
local function brakeAcc(v)
  if usingCar() then return St.model.brake(v) * S.brakeMult * PAL.calRatio(CAL.brakeB, v) end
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

PAL.profile = require('profile')

-- cornerSpeed with an extra lateral acceleration that does not depend on speed (banking, m/s^2)
function PAL.cornerSpeedAdd(k, mult, add)
  local cap = (usingCar() and St.model and St.model.vWetCap) or VCAP
  if cap > VCAP then cap = VCAP end
  if latAcc(cap) * mult + add >= k * cap * cap then return cap end
  local lo, hi = 0, cap
  for _ = 1, 22 do
    local mid = (lo + hi) * 0.5
    if latAcc(mid) * mult + add >= k * mid * mid then lo = mid else hi = mid end
  end
  return lo
end

-- Max speed from curvature + braking ramp computed backwards.
-- sf is the corner speed margin, sb the braking margin.
-- withAccel also limits how fast the car can accelerate out of corners.
-- gs scales grip and braking (used to estimate the uncertainty).
-- Braking and acceleration only get what turning leaves free at each point (PAL.circle).
-- The car's limits at 0, 1, 2 ... m/s for one profile: lateral, braking and acceleration, read by linear interpolation.
-- latAcc / brakeAcc / accelAt go through the model, the per-speed calibration and the learned acceleration on every
-- call, and the profile called them about half a million times: 30-60 ms in one frame, at every corner's apex (the
-- learning recomputes the profile there), and the car twitched mid-corner. Built once per profile: about 360 calls.
local PT = { lat = {}, brk = {}, acc = {} }
local function buildTables()
  local top = math.floor(VCAP) + 2
  for k = 0, top do PT.lat[k], PT.brk[k], PT.acc[k] = latAcc(k), brakeAcc(k), accelAt(k) end
  PT.top = top
end
local function lk(t, v) return PAL.profile.look(t, v, PT.top) end

-- Inside a sliced recompute (PAL.startSlice), gives the frame back every `every` points; otherwise does nothing
local function breathe(i, every)
  if PAL.slicing and i % every == 0 then coroutine.yield() end
end

-- What a profile needs besides the line: the car's limits, the shape of the road (PAL.verticalShape: extra load in a
-- compression, less on a crest, and the slope) and its banking, g * sin(angle) of the road tilted towards the inside of
-- the turn (the turn read from the drawn line).
local function profileInputs()
  buildTables()
  local KV, SN, XS = PAL.KV or {}, PAL.SN or {}, PAL.XS or {}
  local q = PAL.profQ or { kv = {}, sn = {}, bank = {} }
  PAL.profQ = q
  local bank = q.bank
  PAL.bankTmp = bank
  local w = math.max(2, math.floor(8 / STEP + 0.5))
  for i = 1, St.N do
    local x = XS[i] or 0
    if x ~= 0 and P[i] and PAL.SX then
      local a, c = P[idx(i - w)], P[idx(i + w)]
      local side = ((a.x + c.x) * 0.5 - P[i].x) * PAL.SX[i] + ((a.z + c.z) * 0.5 - P[i].z) * PAL.SZ[i]
      local turn = side > 0 and 1 or (side < 0 and -1 or 0)
      bank[i] = -G * turn * x / math.sqrt(1 + x * x)
    else
      bank[i] = 0
    end
    q.kv[i], q.sn[i] = KV[i] or 0, SN[i] or 0
  end
  q.N, q.top, q.lat, q.brk, q.acc = St.N, PT.top, PT.lat, PT.brk, PT.acc
  -- on a wet road the car model also gives a top speed for the straights (aquaplaning)
  q.cap = math.min(VCAP, (usingCar() and St.model and St.model.vWetCap) or VCAP)
  return q
end

local function profileInto(vt, vp, kk, dd, sf, sb, useGM, withAccel, gs)
  PAL.profile.run(vt, vp, kk, dd, profileInputs(), sf, sb, useGM and GM or nil, useGM and PAL.bm or nil, withAccel, gs, breathe)
end

local function lapTimeOf(vp, dd)
  local t = 0
  for i = 1, PAL.open and St.N - 1 or St.N do t = t + dd[i] / math.max(1, vp[i]) end
  return t
end

-- What each corner's speed in a profile was computed from: the learning compares a pass with that, not with the learned
-- values or the car model of the moment, which may be newer than the line shown (PAL.need).
local function shownFrom(c, vt)
  local v = vt[c.m] or 0
  return { v = v, lat = lk(PT.lat, v), brk = lk(PT.brk, v), gm = GM[c.m] or 1, bm = c.bmult or 1, sf = S.safety }
end

-- Grip multiplier corner c needs, with the car model as it is now, for its speed to be v without the safety margin (with
-- the margin in it, driving at the limit taught it away)
function PAL.need(c, v)
  local s = c.shown
  if not s or s.v < 1 then return c.mult end
  return s.gm * (s.sf or 1) * (v * v) / (s.v * s.v) * s.lat / math.max(0.1, latAcc(v))
end

-- The speeds the colours, the brake marker and the HUD use (PAL.profile.single). After every new VP.
function PAL.showSpeeds()
  PAL.profile.single(St.VD, VP, K, D, PAL.profQ or profileInputs(), S.safety, GM)
end

-- Drawn line (with learning) + AI line at the limit (for the virtual time)
local function computeProfile()
  PAL.slice = nil        -- a sliced recompute in progress is for an older state (and shares tables with this one)
  local t0 = os.clock()
  profileInto(VT, VP, K, D, S.safety, S.brakeSafety, true)
  PAL.showSpeeds()
  for _, c in ipairs(St.CORN) do c.shown = shownFrom(c, VT) end
  profileInto(VTA, VPA, KA, DA, 1.0, 1.0, true, true)
  local ms = (os.clock() - t0) * 1000
  if ms > 15 and os.clock() - (PAL.slowAt or -99) > 30 then
    PAL.slowAt = os.clock()
    Log.write('info', string.format('speed profile took %.0f ms (two laps)', ms))
  end
  if not PAL.uncertDirty then return end
  PAL.uncertDirty = false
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

-- What a pass teaches, a lift corner, the lap confirmed, a new best lap and any change of the car model (tyre
-- temperature, fuel, air, calibration) ask for a new speed profile here. Computing it in one frame took 30-60 ms, in the
-- middle of corners (CSP logged hundreds of slow frames in a session, one ended in a crash), so while driving it is
-- computed on another CPU core (PAL.askWorker), or a slice per frame when that is not available (PAL.startSlice), and
-- shown between corners; stopped, in the pits or paused, in one go.
function PAL.later(full)
  PAL.laterAt = PAL.laterAt or os.clock()
  if full then PAL.laterFull = true end
end

PAL.uncertDirty = true
local function recomputeAll()
  PAL.uncertDirty = true
  computeProfile()
  profileBase()
end

-- The worker (profileworker.lua) is started once, with the memory it shares with the app. Each request copies the inputs
-- there (a fraction of a ms) and the result is copied back. nil = not started, false = not available here.
PAL.WORKER_WAIT = 3    -- s without an answer: it is taken as not available, and the main thread does it
local function profileWorker()
  if PAL.pw ~= nil then return PAL.pw end
  PAL.pw = false
  if not (ac.startBackgroundWorker and ac.connect and ac.StructItem) or _G.__carlineNoWorker then return false end
  local N, top = St.N, math.floor(VCAP) + 2
  local ok, err = pcall(function()
    local mem = ac.connect(PAL.profile.layout(N, top))
    mem.alive, mem.req, mem.ack = 0, 0, 0
    ac.startBackgroundWorker('profileworker', { N = N, top = top }, function(e)
      if e and PAL.pw then
        PAL.pw = false
        Log.write('warn', 'speed profile worker stopped, using the main thread: ' .. tostring(e))
      end
    end)
    PAL.pw = { mem = mem, N = N, top = top }
  end)
  if not ok then
    PAL.pw = false
    Log.write('warn', 'speed profile worker not available, using the main thread: ' .. tostring(err))
  end
  return PAL.pw
end

-- Sends the request. False if the worker is not there (yet)
function PAL.askWorker(full)
  local w = profileWorker()
  if not w or w.mem.alive ~= 1 or w.N ~= St.N then return false end
  local ok, err = pcall(function()
    local m, q = w.mem, profileInputs()
    for k = 0, w.top do m.lat[k], m.brk[k], m.acc[k] = q.lat[k], q.brk[k], q.acc[k] end
    local bm = PAL.bm or {}
    for i = 1, w.N do
      m.k[i], m.d[i], m.ka[i], m.da[i] = K[i], D[i], KA[i], DA[i]
      m.kv[i], m.sn[i], m.bank[i], m.gm[i], m.bm[i] = q.kv[i], q.sn[i], q.bank[i], GM[i] or 1, bm[i] or 1
    end
    m.cap, m.sf, m.sb, m.full = q.cap, S.safety, S.brakeSafety, full and 1 or 0
    w.req = m.req + 1
    m.req = w.req
  end)
  if not ok then
    PAL.pw = false
    Log.write('warn', 'speed profile worker failed, using the main thread: ' .. tostring(err))
  end
  return ok
end

-- The answer, copied into b. nil = not there yet, false = none or not usable (the worker is not used again)
function PAL.workerAnswer(b, full)
  local w = PAL.pw
  local why = 'stopped'
  if w then
    local m = w.mem
    if m.ack ~= w.req then
      if os.clock() - PAL.sliceT < PAL.WORKER_WAIT then return nil end
      why = 'no answer'
    else
      local good = true
      for i = 1, w.N do
        b.vt[i], b.vp[i], b.at[i], b.ap[i] = m.vt[i], m.vp[i], m.at[i], m.ap[i]
        if full then b.bt[i], b.bp[i] = m.bt[i], m.bp[i] end
        if not (b.vp[i] > 0 and b.vp[i] < 200 and b.ap[i] > 0 and b.ap[i] < 200) then good = false end
      end
      if good then
        if not PAL.pwLogged then
          PAL.pwLogged = true
          Log.write('info', 'speed profile computed on another CPU core')
        end
        return true
      end
      why = 'bad answer'
    end
  end
  PAL.pw = false
  Log.write('warn', 'speed profile worker: ' .. why .. ', using the main thread')
  return false
end

-- Speed profile a slice per frame, into tables of its own: the line keeps the old speeds until PAL.showSlice copies
-- them, in one go. full: the car model changed too, so the untrained line needs its profile again.
PAL.SLICE_GAP = 5      -- s between recomputes while driving
function PAL.startSlice(full)
  local b = PAL.sliceBuf or { vt = {}, vp = {}, at = {}, ap = {}, bt = {}, bp = {} }
  PAL.sliceBuf = b
  PAL.sliceT = os.clock()
  local bms = {}      -- the braking factors as they are now: a pass may teach new ones before this is shown
  for _, c in ipairs(St.CORN) do bms[c] = c.bmult or 1 end
  local function note()
    for _, c in ipairs(St.CORN) do
      c.shownNext = shownFrom(c, b.vt)
      c.shownNext.bm = bms[c] or 1
    end
  end
  local asked = PAL.askWorker(full)
  PAL.slice = { full = full, co = coroutine.create(function()
    if asked then
      local r = PAL.workerAnswer(b, full)
      while r == nil do coroutine.yield() r = PAL.workerAnswer(b, full) end
      if r then note() return end
      -- time has passed: what was learned meanwhile goes in together with the car model of now
      St.hooks.applyGM()
      for _, c in ipairs(St.CORN) do bms[c] = c.bmult or 1 end
    end
    profileInto(b.vt, b.vp, K, D, S.safety, S.brakeSafety, true)
    note()
    profileInto(b.at, b.ap, KA, DA, 1.0, 1.0, true, true)
    if full then profileInto(b.bt, b.bp, KA, DA, S.safety, S.brakeSafety, false) end
  end) }
end

-- One step of it. True when it is ready to be shown.
function PAL.stepSlice()
  local s = PAL.slice
  if not s then return false end
  if s.ready then return true end
  PAL.slicing = true
  local ok, err = coroutine.resume(s.co)
  PAL.slicing = false
  if not ok then
    PAL.slice = nil
    Log.write('error', 'sliced speed profile: ' .. tostring(err))
    return false
  end
  s.ready = coroutine.status(s.co) == 'dead'
  return s.ready
end

-- Shows it, and says which corners changed most
function PAL.showSlice()
  local s, b = PAL.slice, PAL.sliceBuf
  PAL.slice = nil
  local ch = {}
  for _, c in ipairs(St.CORN) do
    local d = (b.vt[c.m] - VT[c.m]) * 3.6
    c.shown = c.shownNext or c.shown
    if math.abs(d) >= 1 then ch[#ch + 1] = { id = c.id, d = d } end
  end
  for i = 1, St.N do
    VT[i], VP[i], VTA[i], VPA[i] = b.vt[i], b.vp[i], b.at[i], b.ap[i]
    if s.full then VTB[i], VPB[i] = b.bt[i], b.bp[i] end
  end
  PAL.showSpeeds()
  if s.full then PAL.uncertDirty = true end     -- the lap estimate waits until the car is stopped
  if #ch == 0 then return end
  table.sort(ch, function(x, y) return math.abs(x.d) > math.abs(y.d) end)
  local t = {}
  for i = 1, math.min(3, #ch) do t[i] = string.format('C%d %+.0f km/h', ch[i].id, ch[i].d) end
  local text = 'Line updated: ' .. table.concat(t, ', ') .. (#ch > 3 and string.format(' (+%d more)', #ch - 3) or '')
  setMsg(text)
  Log.write('info', text)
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
    local ok, res = pcall(io.save, path, text, true)      -- true: through a temporary file, so it is never left half written
    if ok and res ~= false then return true end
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
-- Readings this far over the model are not believed: kerbs and bumps in corners. Braking has less of that, and hits are
-- left out. A car whose downforce was not understood (info.aeroBad) can really do 2 or 3 times what its model says: with
-- 1.30 for everything, what an RSS formula car did was thrown away and its braking points stayed early for good.
local CAL_MAX, CAL_MAX_BRK, CAL_MAX_BAD = 1.30, 1.80, 3.5
local SEEN_LAT, SEEN_BRK = {}, {}    -- what the car did over its model per 10 km/h, this session (see genNote)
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
  -- Tyres: the game's own temperature grip multiplier of each wheel (StateWheel.temperatureMultiplier, the average of
  -- the four) and the distance they have done (tyreVirtualKM, for the car's WEAR_CURVE). Cold tyres or worn ones grip
  -- less and the model knew nothing of it. In steps of 2% and 1 km so the model is not rebuilt every frame.
  local wh = field(car, 'wheels')
  local tm, tn, km, kn = 0, 0, 0, 0
  if wh then
    for w = 0, 3 do
      local okW, wt = pcall(function() return wh[w] end)
      if okW and wt then
        local m = field(wt, 'temperatureMultiplier')
        if type(m) == 'number' and m > 0.3 and m < 1.5 then tm, tn = tm + m, tn + 1 end
        local d = field(wt, 'tyreVirtualKM')
        if type(d) == 'number' and d >= 0 then km, kn = km + d, kn + 1 end
      end
    end
  end
  -- Each change rebuilds the model and recomputes every profile (~50 ms in a frame: CSP logged it as a slow script), and
  -- the temperature multiplier hovers around any step, so it only moves when it is 4% away from the value in use (then
  -- to the nearest 5%), and the wear distance in 5 km steps.
  local tNow = tn > 0 and tm / tn or 1
  if not PAL.tyreTempUsed or math.abs(tNow - PAL.tyreTempUsed) >= 0.04 then
    PAL.tyreTempUsed = math.floor(tNow * 20 + 0.5) / 20
  end
  o.tyreTemp = PAL.tyreTempUsed
  o.tyreKm = kn > 0 and math.floor(km / kn / 5) * 5 or 0
  -- Air density from the air temperature and the pressure where the car is (p / (R T)): cold or low air is denser,
  -- with more downforce and more drag. In steps of 1%.
  local T = field(sim, 'ambientTemperature')
  if type(T) == 'number' and T > -40 and T < 60 then
    local okP, pk = pcall(ac.getAirPressure, field(car, 'position'))
    local pr = (okP and type(pk) == 'number' and pk > 50 and pk < 120) and pk or 101.325
    o.airDensity = math.floor(pr * 1000 / (287.05 * (T + 273.15)) * 100 + 0.5) / 100
  end
  return o
end

local function inputsKey(o)
  local w = {}
  for i = 0, 12 do
    if o.wingAngles[i] then w[#w + 1] = i .. '=' .. o.wingAngles[i] end
  end
  return string.format('%s|%d|%.2f|%s|%.3f|%s|%.2f|%.2f|%.2f|%.2f|%d|%.2f', tostring(o.compound), math.floor((o.fuel or 0) / 5),
    o.brakeBias or 0, tostring(o.abs), o.roadGrip or 1, table.concat(w, ','), o.water or 0, o.wetLoss or 0, o.live or 1,
    o.tyreTemp or 1, o.tyreKm or 0, o.airDensity or 1.225)
end

-- Protected cars (data.acd not readable; see M.KINDS in carmodel.lua): what the car was seen doing, per 10 km/h, in g on
-- a flat road at full grip. The second best of readings at least 5 s apart, so one kerb or bump alone teaches nothing.
-- Cars with readable data keep the same kind of readings, as a ratio to their model (SEEN_LAT, SEEN_BRK).
local GEN = { L = {}, B = {} }

local function genDescribe()
  if GEN.id == St.carId and GEN.desc then return GEN.desc end
  local text = nil
  pcall(function() text = readFile(ac.getFolder(ac.FolderID.ContentCars) .. '/' .. St.carId .. '/ui/ui_car.json') end)
  GEN.id, GEN.desc = St.carId, CarModel.describe(text, St.carId)
  return GEN.desc
end

local function genNote(t, b, g)
  local o, now = t[b], os.clock()
  if not o then t[b] = { a = g, at = now, b = 0 } return end
  if now - o.at < 5 then
    if g > o.a then o.a, o.at = g, now end      -- still the same corner
  elseif g > o.a then o.a, o.b, o.at = g, o.a, now
  elseif g > o.b then o.b = g end
end

local function genFit(desc)
  local kind = CarModel.KINDS[desc.kind]
  local function obs(t)
    local out = {}
    for b, o in pairs(t) do if o.b > 0 then out[#out + 1] = { (b + 0.5) * 10 / 3.6, o.b } end end
    table.sort(out, function(x, y) return x[1] < y[1] end)
    return out
  end
  local cla = PAL.aeroLive and PAL.aeroLive.cla
  local mass = desc.mass and desc.mass + 100 or PAL.aeroLive and PAL.aeroLive.mass
  desc.lat = CarModel.fitGrip(CarModel.withAero(kind.lat, cla, mass), obs(GEN.L))
  desc.brk = CarModel.fitGrip(CarModel.withAero(kind.brk, cla, mass), obs(GEN.B))
end

-- Returns true if the model changed (force: rebuild even if nothing changed)
function rebuildModel(car, force)
  if not car then return false end
  local o = liveInputs(car)
  local key = inputsKey(o)
  if key == modelKey and not force then return false end
  modelKey, St.modelInputs = key, o
  o.aeroLive = PAL.aeroLive
  local ok, m, e = pcall(CarModel.build, carSource(), o)
  if ok and m and PAL.calOld then
    PAL.calOld = nil
    CAL.latB, CAL.brakeB = {}, {}
  end
  if ok and m and m.info.aeroBad and not o.aeroLive then
    -- its downforce was not understood and hasn't been measured yet: what cars of its kind have, instead of none
    o.aeroLive = CarModel.kindAero(genDescribe().kind, m.info.mass, m.info.cg)
    if o.aeroLive then
      ok, m, e = pcall(CarModel.build, carSource(), o)
      if not PAL.kindSaid then
        PAL.kindSaid = true
        Log.write('info', string.format('aero of %s not understood: starts with that of a "%s", ClA %.2f, CdA %.2f', St.carId, genDescribe().kind, o.aeroLive.cla, o.aeroLive.cda))
      end
    end
  end
  if ok and m and m.info.generic then
    o.protected = genDescribe()
    if not o.protected.lat then genFit(o.protected) end
    CAL.latB, CAL.brakeB = {}, {}       -- these correct a model made from data
    ok, m, e = pcall(CarModel.build, carSource(), o)
  end
  if ok and m then
    St.model, modelErr = m, nil
    local i = m.info
    if i.generic then Log.write('warn', 'car data of ' .. St.carId .. ' not readable (protected data.acd?): starts as "' .. tostring(i.kind) .. string.format('", corners %.2f g + %.2f at 200 km/h, braking %.2f g + %.2f, learning from driving', i.latFit[1], i.latFit[2] * 3086, i.brkFit[1], i.brkFit[2] * 3086)) end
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

-- calib_<car>.txt: "v5", then one row per seen speed bucket: L;<bucket>;<ratio> (lateral) or B;<bucket>;<ratio> (braking).
-- The old file (two numbers, one factor for every speed) is ignored: it was the flat factor described at PAL.calRatio.
-- So are the L and B rows of "v2": they were the single highest reading ever, banking included, and a car that had them
-- got a line about 12% faster in slow corners than its data gives. Its X and Y rows (protected cars) are still good.
function loadCalibration()
  CAL.latB, CAL.brakeB = {}, {}
  SEEN_LAT, SEEN_BRK = {}, {}
  GEN.L, GEN.B, GEN.desc = {}, {}, nil
  PAL.aeroLive, PAL.aeroSum, PAL.aeroLogged, PAL.aeroLoad, PAL.aeroAvg = nil, nil, nil, nil, nil
  local text = readFile(calPath())
  local ver = text and text:sub(1, 2)
  -- up to v4 what was learned could be too high: from the rain, from braking in a dip, or each time the downforce
  -- estimate changed (PAL.rescale). It is learned again.
  PAL.calOld = ver ~= 'v5'
  if ver == 'v2' or ver == 'v3' or ver == 'v4' or ver == 'v5' then
    local cla, cda, front, mass = text:match('W;([%d%.%-]+);([%d%.]+);([%d%.]+);([%d%.]+)')
    if cla and not PAL.calOld then PAL.aeroLive = { cla = tonumber(cla), cda = tonumber(cda), front = tonumber(front), mass = tonumber(mass) } end
    for kind, b, g in text:gmatch('([XY]);(%d+);([%d%.]+)') do
      g = math.min(8, tonumber(g) or 0)
      GEN[kind == 'X' and 'L' or 'B'][tonumber(b)] = { a = g, b = g, at = -99 }
    end
    for kind, b, r in (ver ~= 'v2' and text or ''):gmatch('([LB]);(%d+);([%d%.]+)') do
      local ratio = math.min(CAL_MAX_BAD, math.max(1, tonumber(r) or 1))
      if kind == 'L' then CAL.latB[tonumber(b)] = ratio else CAL.brakeB[tonumber(b)] = ratio end
    end
  end
  PAL.calBases[CAL.latB], PAL.calBases[CAL.brakeB] = nil, nil
end

local function saveCalibration()
  local t = { 'v5' }
  local a = PAL.aeroLive      -- downforce and drag as the game reported them (PAL.trackAero)
  if a then t[2] = string.format('W;%.3f;%.3f;%.3f;%.0f', a.cla, a.cda, a.front, a.mass) end
  for b, r in pairs(CAL.latB or {}) do t[#t + 1] = string.format('L;%d;%.4f', b, r) end
  for b, r in pairs(CAL.brakeB or {}) do t[#t + 1] = string.format('B;%d;%.4f', b, r) end
  for b, o in pairs(GEN.L) do if o.b > 0 then t[#t + 1] = string.format('X;%d;%.3f', b, o.b) end end
  for b, o in pairs(GEN.B) do if o.b > 0 then t[#t + 1] = string.format('Y;%d;%.3f', b, o.b) end end
  writeFile(calPath(), table.concat(t, '\n'))
end

function resetCalibration()
  GEN.L, GEN.B, GEN.desc = {}, {}, nil
  CAL.latB, CAL.brakeB = {}, {}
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
  local b = math.floor(St.v * 3.6 / 10)
  -- without what the banking, a compression or the slope add (the profile adds them again)
  local kv, sn = PAL.KV and PAL.KV[St.ci] or 0, PAL.SN and PAL.SN[St.ci] or 0
  local lat = (latF - math.max(0, PAL.bankTmp and PAL.bankTmp[St.ci] or 0)) / math.max(0.8, 1 + St.v * St.v * math.max(0, kv) / G)
  -- Braking is averaged as a ratio to the model, and faster than cornering: a car with downforce brakes harder the faster
  -- it goes, and averaging m/s^2 gave the braking of 300 km/h to 200, where it does less, and lost half of the start.
  -- accSmooth is what the car did dt / 0.15 ago: compared with the model at the speed it had then.
  local mb = math.max(1, St.model.brake(St.v + math.max(0, -St.accSmooth) * dt / 0.15))
  brkF = brkF + ((brk > 0.5 and math.max(0, -St.accSmooth - G * math.max(0, sn)) / mb / (1 + St.v * St.v * math.max(0, kv) / G) or 0) - brkF) * math.min(1, dt / 0.10)
  -- the two filters (this one and accSmooth) show what the car did a moment ago, when it was faster
  local vb = St.v + brkF * mb * (0.10 + dt / 0.15)
  local bb, slow = math.floor(vb * 3.6 / 10), brkF * math.max(1, St.model.brake(vb))
  if (St.modelInputs and St.modelInputs.water or 0) > 0.02 then return end      -- only on a dry road: it is saved per car
  if St.model.info.generic then
    local grip = math.max(0.5, St.model.info.gripUsed or 1)
    if lat > 0.5 * G then genNote(GEN.L, b, lat / G / grip) end
    if slow > 0.5 * G then genNote(GEN.B, bb, slow / G / grip) end
    return
  end
  local rl, rb = lat / math.max(1, St.model.lat(St.v)), brkF
  local bad = St.model.info.aeroBad
  local hit = PAL.hits and PAL.hits.t - PAL.hits.at < 1
  if rl > 0.5 and rl < (bad and CAL_MAX_BAD or CAL_MAX) and not (bad and hit) then genNote(SEEN_LAT, b, rl) end
  if rb > 0.5 and rb < (bad and CAL_MAX_BAD or CAL_MAX_BRK) and not hit then genNote(SEEN_BRK, bb, rb) end
end

-- Per speed bucket: what the car was seen doing against what the model says there. Only buckets where it did more.
local function raiseBuckets(seen, into)
  local changed, top = false, 1
  for b, o in pairs(seen) do
    if o.b > (into[b] or 1) + 0.01 then into[b], changed = o.b, true end
    top = math.max(top, into[b] or 1)
  end
  if changed then PAL.calBases[into] = nil end
  return changed, top
end

-- Call before changing the car model, and what it returns after. What the model now gives was partly learned by the
-- corners already, from the same g-forces: it is taken out of them, or the same pass counts twice and the line ends up
-- faster than anything the car has done.
local function keepCorners()
  local lat0, brk0 = {}, {}
  -- compared at the speed the corner has been taken at, which may still be above the one drawn
  local function at(c) return math.max(VT[c.m] or 0, c.bestV or 0, c.pend and c.pend.pass.minV < 1e8 and c.pend.pass.minV or 0) end
  for i, c in ipairs(St.CORN) do lat0[i], brk0[i] = latAcc(at(c)), brakeAcc(at(c)) end
  return function()
    for i, c in ipairs(St.CORN) do
      local v = at(c)
      local ql, qb = lat0[i] / math.max(0.1, latAcc(v)), brk0[i] / math.max(0.1, brakeAcc(v))
      local function less(x, q) return x > 1 and math.max(1, x * q) or x end
      -- a braking factor under 1 too: the car brakes what it brakes, whatever the model says now
      local function same(x, q) return x < 1 and math.min(1, math.max(0.5, x * q)) or less(x, q) end
      c.mult, c.bmult = less(c.mult, ql), same(c.bmult or 1, qb)
      local pd = c.pend
      if pd then pd.m0, pd.m1, pd.b0, pd.b1 = less(pd.m0, ql), less(pd.m1, ql), same(pd.b0, qb), same(pd.b1, qb) end
    end
  end
end

-- Downforce and drag as the game reports them (ac.getCarPhysics: cl and cd of every wing, area included, cl negative for
-- downforce), averaged over 4 s of driving fast and straight. Only a fallback: used when the car's data can't be read or
-- makes no sense (info.aeroBad in carmodel.lua). The load on the tyres must agree with it. Returns true if the model
-- changed. Written once to carline.log next to the file's values, also when these are the ones used.
PAL.AERO_T = 4
function PAL.rescale(cal, seen, old, new)
  local function q(b) local v = (b + 0.5) * 10 / 3.6 return old(v) / math.max(0.1, new(v)) end
  for b, r in pairs(cal) do cal[b] = math.max(1, r * q(b)) end
  for b, o in pairs(seen) do o.a, o.b = o.a * q(b), o.b * q(b) end
  PAL.calBases[cal] = nil
end
function PAL.trackAero(car, dt)
  if not St.model or PAL.aeroOff or type(ac.getCarPhysics) ~= 'function' then return false end
  local info = St.model.info
  local wanted = info.generic or info.aeroBad
  local wait = PAL.aeroLoad and not PAL.aeroLive and 5 or 60      -- the second reading of the tyre load comes soon
  if PAL.aeroLogged and not (wanted and os.clock() - PAL.aeroLogged > wait) then return false end
  local acc = field(car, 'acceleration')
  if St.v < 33 or not acc or math.abs(acc.x) > 0.4 or (field(car, 'brake') or 0) > 0.05 or field(car, 'drsActive') == true then return false end
  local ph = ac.getCarPhysics(0)
  if not ph or field(ph, 'isAvailable') == false then return false end
  local wings = field(ph, 'wings')
  if not wings then PAL.aeroOff = true return false end
  local cl, cd, n = 0, 0, #wings
  for i = 0, n - 1 do cl, cd = cl - wings[i].cl, cd + wings[i].cd end
  local fz, wh = 0, field(car, 'wheels')
  for i = 0, 3 do
    local x = wh and field(wh[i], 'load')
    fz = type(x) == 'number' and fz and fz + x or nil
  end
  local s = PAL.aeroSum or { t = 0, cl = 0, cd = 0, fz = 0, q = 0, lf = 0, lr = 0 }
  PAL.aeroSum = s
  local function add(k, x) s[k] = s[k] + (type(x) == 'number' and x or 0) * dt end
  s.t = s.t + dt
  -- the load without what a compression or a crest adds
  local kv = PAL.KV and PAL.KV[St.ci] or 0
  if type(fz) == 'number' then fz = fz - (field(car, 'mass') or info.mass) * St.v * St.v * kv end
  add('cl', cl) add('cd', cd) add('fz', fz) add('q', 0.5 * (St.modelInputs and St.modelInputs.airDensity or 1.225) * St.v * St.v)
  add('lf', field(car, 'aeroLiftFront')) add('lr', field(car, 'aeroLiftRear'))
  if s.t < PAL.AERO_T then return false end
  PAL.aeroSum = nil
  local mass = field(car, 'mass')
  if type(mass) ~= 'number' or mass < 200 then mass = info.mass end
  local a = { cla = s.cl / s.t, cda = s.cd / s.t, front = info.cg or 0.5, mass = mass }
  local lf, lr = s.lf / s.t, s.lr / s.t
  if lf * lr > 0 then a.front = math.min(0.8, math.max(0.2, lf / (lf + lr))) end
  local byLoad = s.fz > 0 and (s.fz - mass * G * s.t) / s.q or nil
  local good = n > 0 and a.cda > CarModel.CDA_MIN and a.cda < 4 and a.cla > -1 and a.cla < 12
    and (not byLoad or math.abs(byLoad - a.cla) < 1 + 0.3 * math.abs(a.cla))
  -- neither the file nor the game's wings make sense (RSS cars with their own physics: rss_gtm_lux_v8, ClA 0.15 in the
  -- file, -0.15 in the game, 2.93 by the load on the tyres): the load is a measurement. Used once two of them agree, 15%
  -- under it, with the drag that usually comes with that downforce.
  local load
  if wanted and not good and byLoad and byLoad > 0.5 and byLoad < 8 then
    local prev = PAL.aeroLoad
    PAL.aeroLoad = byLoad
    if prev and math.abs(prev - byLoad) < 0.2 * math.max(prev, byLoad) then
      load = true
      a.cla = 0.85 * (prev + byLoad) / 2
      a.cda = 0.55 + 0.2 * a.cla
      a.front = info.cg or 0.5
    end
  end
  if load and not PAL.aeroLive then
    Log.write('info', string.format('aero of %s: from the load on the tyres, ClA %.2f, drag estimated CdA %.2f', St.carId, a.cla, a.cda))
  end
  if not PAL.aeroLogged then
    Log.write('info', string.format('aero of %s: file ClA %.2f CdA %.2f | game ClA %.2f CdA %.2f (%d wings, front %.2f, lift %.3f/%.3f, drag %s, ClA from tyre load %s) | used: %s',
      St.carId, info.fileCla or 0, info.fileCda or 0, a.cla, a.cda, n, a.front, lf, lr, tostring(field(car, 'aeroDrag')),
      byLoad and string.format('%.2f', byLoad) or 'n/a', not wanted and 'file' or good and 'game' or PAL.aeroLoad and 'tyre load, if a second reading agrees' or 'neither makes sense'))
  end
  PAL.aeroLogged = os.clock()
  if not (wanted and (good or load)) then return false end
  local old = PAL.aeroLive
  -- the average of every reading: taken one by one they went from 2.5 to 3.4 on the same car (rss_mpl_adonis_v12), and
  -- fast corners jumped 24 km/h up and down
  local avg = PAL.aeroAvg or old and { n = 3, cla = old.cla, cda = old.cda } or { n = 0, cla = 0, cda = 0 }
  avg.n = math.min(20, avg.n + 1)
  avg.cla, avg.cda = avg.cla + (a.cla - avg.cla) / avg.n, avg.cda + (a.cda - avg.cda) / avg.n
  PAL.aeroAvg = avg
  a.cla, a.cda = avg.cla, avg.cda
  if old and math.abs(a.cla - old.cla) < 0.12 * math.max(1, math.abs(old.cla)) and math.abs(a.cda - old.cda) < 0.12 * old.cda then return false end
  local after = keepCorners()
  PAL.aeroLive = a
  if info.generic then genFit(genDescribe()) end
  local was = St.model
  rebuildModel(car, true)
  if not St.model then return false end
  if not info.generic then
    -- what was learned is a ratio to the model: with more downforce in it, the same grip is a smaller ratio. Left as it
    -- was, every change of downforce added grip the car never showed.
    PAL.rescale(CAL.latB, SEEN_LAT, was.lat, St.model.lat)
    PAL.rescale(CAL.brakeB, SEEN_BRK, was.brake, St.model.brake)
  end
  after()
  saveCalibration()
  setMsg(load and 'Downforce of this car measured from the tyres' or 'Downforce of this car read from the game')
  return true
end

-- Raises the model, at the speeds where the car did more than it predicts. Returns true if it changed.
function applyCalibration()
  if not St.model then return false end
  local after = keepCorners()
  local cl, cb, tl, tb
  if St.model.info.generic then
    local d = genDescribe()
    local l0, b0 = d.lat, d.brk
    genFit(d)
    local function moved(x, y)
      for _, v2 in ipairs({ 400, 3000 }) do
        if math.abs((x[1] + x[2] * v2) / (y[1] + y[2] * v2) - 1) > 0.015 then return true end
      end
    end
    cl, cb = moved(d.lat, l0), moved(d.brk, b0)
    if not (cl or cb) then d.lat, d.brk = l0, b0 return false end
    rebuildModel(ac.getCar(0), true)
    if not St.model then return false end
  else
    cl, tl = raiseBuckets(SEEN_LAT, CAL.latB)
    cb, tb = raiseBuckets(SEEN_BRK, CAL.brakeB)
  end
  if not (cl or cb) then return false end
  after()
  saveCalibration()
  if St.model.info.generic then
    local v = 150 / 3.6
    setMsg(string.format('Learning this car: %.2f g in corners, %.2f g braking (at 150 km/h)', St.model.lat(v) / G, St.model.brake(v) / G))
    return true
  end
  setMsg(string.format('Car is stronger than its data at some speeds: grip up to x%.2f, braking up to x%.2f', tl, tb))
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
    if math.abs((c.bmult or 1) - 1) > 0.0001 then
      for o = -c.zsOff, 0 do
        local j = idx(c.m + o)
        if c.bmult > 1 and c.bmult > bm[j] or c.bmult < 1 and bm[j] <= 1 and c.bmult < bm[j] then bm[j] = c.bmult end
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
      c.bmult or 1) .. ';9;' .. (c.tLen or 0)       -- 9: learned both ways (LRN.brakeDown)
  end
  local acc = {}
  for b = 0, 40 do acc[#acc + 1] = string.format('%.3f', ACCL[b] or 0) end
  t[#t + 1] = 'A;' .. string.format('%.2f', St.vTopSeen) .. ';' .. table.concat(acc, ',')
  t[#t + 1] = 'B;' .. string.format('%d', St.bestLapMs)
  for _, c in ipairs(St.CORN) do
    if c.lift then t[#t + 1] = string.format('T;%d;%.3f', c.m, c.liftV or 0) end
    if c.own then
      local parts = {}
      for i2, o in ipairs(c.own) do parts[i2] = string.format('%.2f', o) end
      t[#t + 1] = 'L;' .. c.m .. ';' .. table.concat(parts, ',')
    end
  end
  for _, l in ipairs(PAL.orphans or {}) do t[#t + 1] = l end
  return table.concat(t, '\n')
end

-- A line made again has its slowest points a few metres away: each saved corner goes to the nearest one, 30 m at most, one
-- to one. Matched by the exact point, making the line again lost most of what was learned. The ones without a corner on
-- this line (the first, quick line joins some) stay in the file (PAL.orphans) for the next line.
function PAL.matchCorners(lines)
  local lift, pairsM, to, taken = {}, {}, {}, {}
  for _, l in ipairs(lines) do
    local t = l:match('^T;(%d+);')
    if t then lift[tonumber(t)] = true end
  end
  for _, l in ipairs(lines) do
    local s = tonumber(l:match('^(%d+);'))
    for _, c in ipairs(s and St.CORN or {}) do
      local d = math.abs((c.m - s + St.N / 2) % St.N - St.N / 2)
      if d <= Cfg.WINDOW_M / 2 / STEP and (c.lift or false) == (lift[s] or false) then pairsM[#pairsM + 1] = { d = d, s = s, c = c } end
    end
  end
  table.sort(pairsM, function(a, b) return a.d < b.d or a.d == b.d and a.s < b.s end)
  for _, q in ipairs(pairsM) do
    if not to[q.s] and not taken[q.c] then to[q.s], taken[q.c] = q.c, true end
  end
  return to, lift
end

local function deserialize(text)
  if not text then return false end
  local lines = {}
  for line in text:gmatch('[^\r\n]+') do lines[#lines + 1] = line end
  if #lines == 0 or lines[1] ~= 'N;' .. St.N then return false end
  local byM, lift = PAL.matchCorners(lines)
  PAL.orphans = {}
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
      c.ownStart = (tonumber(f[13]) or 0) + ((tonumber(f[1]) - c.m + St.N / 2) % St.N - St.N / 2)
      c.tLen = tonumber(f[16]) or 0
      if c.tLen <= 0 then c.tLen = nil end
      c.bmult = f[15] == '9' and math.min(2.0, math.max(0.7, tonumber(f[14]) or 1)) or 1     -- older files only ever went up
    elseif tonumber(f[1]) and #f >= 5 then
      if not lift[tonumber(f[1])] and #PAL.orphans < 60 then PAL.orphans[#PAL.orphans + 1] = lines[li] end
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
    c.bmult, c.pend, c.tLen = 1, nil, nil
    c.slowV, c.softR, c.early, c.cool = nil, nil, nil, nil
    c.bestT, c.baseSum, c.baseN, c.lastT, c.lastDelta = 0, 0, 0, 0, nil
    c.ownT, c.aiBestT, c.useOwn, c.own, c.ownStart, c.aiVirtT = 0, 0, false, nil, 0, 0
  end
  St.bestLapMs = 0
  PAL.orphans = nil
end

-- Your own lines are offsets from the line they were driven on: a line made again starts without them
local function resetLines()
  for _, c in ipairs(St.CORN) do
    c.ownT, c.useOwn, c.own, c.ownStart, c.ownSeen, c.aiG = 0, false, nil, 0, nil, nil
  end
end

local function loadLearning(suffix)
  PAL.dropLiftCorners()
  local text = readFile(learnPath(suffix))
  if text and text:sub(1, #('N;' .. St.N)) == 'N;' .. St.N then
    for m, v in text:gmatch('\nT;(%d+);([%d%.%-]+)') do PAL.addLiftCorner(tonumber(m), tonumber(v) or 0) end
  end
  resetCorners()
  local ok = deserialize(text)
  if PAL.dropOwn and St.saveKey:find('_opt', 1, true) then
    PAL.dropOwn = nil
    resetLines()
    if ok then saveLearning() end
  end
  applyGM()
  applyLines()
  PAL.uncertDirty = true      -- the ideal lap is another one
  computeProfile()
  return ok
end

-- The car's own top speed: from its data (power, drag, gearing), else the fastest speed seen, else the table cap.
-- A corner is a place where the car cannot hold this speed, whatever the car is.
function PAL.topSpeed()
  if usingCar() and St.model and St.model.vTop then return math.min(St.model.vTop, VCAP) end
  if St.vTopSeen > 40 then return St.vTopSeen end
  return VCAP
end

-- Metres the car needs to go from speed v1 down to v2 at full braking, or up from v1 to v2 at full throttle, from
-- the car's own tables (1 m/s steps). The lengths of the corner zones come from these, so an F1 car and a road car
-- get what each really needs, instead of the same number of metres.
function PAL.brakeDist(v1, v2)
  local d, v = 0, v1
  while v > v2 + 1e-6 do
    local nv = math.max(v2, v - 1)
    d = d + (v * v - nv * nv) / (2 * math.max(1, S.brakeSafety * brakeAcc((v + nv) * 0.5)))
    v = nv
  end
  return d
end

function PAL.accelDist(v1, v2)
  local d, v, guard = 0, v1, 0
  while v < v2 - 1e-6 and guard < 400 do
    local nv = math.min(v2, v + 1)
    d = d + (nv * nv - v * v) / (2 * math.max(0.3, accelAt((v + nv) * 0.5)))
    v, guard = nv, guard + 1
  end
  return d
end

-- Sorts the corners, numbers them and gives each its zone: it starts where the car must begin to brake from its top
-- speed to this corner's speed, and ends after the same distance at most (or where the car is back to top speed).
-- infL/infR: how far each side the corner keeps the speed within Cfg.INFLUENCE of its apex speed, no farther than
-- the car needs to brake / accelerate through that change of speed.
function PAL.layoutCorners()
  table.sort(St.CORN, function(a, b) return a.m < b.m end)
  for i = 1, St.N do ZONE[i] = nil end
  local nC = #St.CORN
  local vTop = PAL.topSpeed()
  local cum, acc = {}, 0
  for i = 1, St.N do cum[i] = acc acc = acc + D[i] end
  for id, c in ipairs(St.CORN) do
    c.id = id
    c.km = cum[c.m] / 1000
    local prev = St.CORN[((id - 2) % nC) + 1]
    local nxt = St.CORN[(id % nC) + 1]
    local gapPrev = nC > 1 and fwdSteps(prev.m, c.m) or St.N
    local gapNext = nC > 1 and fwdSteps(c.m, nxt.m) or St.N
    local vi = math.min(VT[c.m], vTop)
    local wayIn = PAL.brakeDist(vTop, vi)
    c.zsOff = math.max(1, math.min(math.ceil(wayIn / STEP), math.floor(gapPrev / 2)))
    c.zeOff = math.max(1, math.min(math.ceil(math.min(PAL.accelDist(vi, vTop), wayIn) / STEP), math.floor(gapNext / 2) - 1))
    local lim = math.min(vTop, VT[c.m] * Cfg.INFLUENCE)
    local maxL = math.ceil(PAL.brakeDist(lim, vi) / STEP)
    local maxR = math.ceil(PAL.accelDist(vi, lim) / STEP)
    c.infL, c.infR = 0, 0
    -- halfway to the next corner at most (applyGM fades it out over 8 points): two corners close together added up, and
    -- the second was asked for a speed nobody had driven
    if nC > 1 then maxL, maxR = math.min(maxL, math.max(0, math.floor(gapPrev / 2) - 4)), math.min(maxR, math.max(0, math.floor(gapNext / 2) - 4)) end
    while c.infL < maxL and VT[idx(c.m - c.infL - 1)] < lim do c.infL = c.infL + 1 end
    while c.infR < maxR and VT[idx(c.m + c.infR + 1)] < lim do c.infR = c.infR + 1 end
    for o = -c.zsOff, c.zeOff do ZONE[idx(c.m + o)] = id end
  end
end

local function newCorner(m, vEntry)
  return { m = m, mult = 1, bmult = 1, passes = 0, clean = 0, bestV = 0, last = '', vEntry = vEntry,
    bestT = 0, baseSum = 0, baseN = 0, lastT = 0,
    ownT = 0, aiBestT = 0, useOwn = false, own = nil, ownStart = 0, aiVirtT = 0 }
end

-- A corner is a lowest point of the corner speed (the nearest ones within Cfg.WINDOW_M compete) where the car cannot
-- hold its top speed and had to slow down: the speed it could reach braking from its top speed is Cfg.PROMINENCE
-- above this one. Corners learned from the driver's lifts (PAL.addLiftCorner) are added when the learning loads.
local function buildCorners()
  St.CORN = {}
  for i = 1, St.N do ZONE[i] = nil end
  local win = math.floor(Cfg.WINDOW_M / STEP)
  local vTop = PAL.topSpeed()
  for i = 1, St.N do
    local vi = VT[i]
    if vi < vTop then
      local isMin = true
      for o = -win, win do
        if o ~= 0 then
          local vo = VT[idx(i + o)]
          if vo < vi or (vo == vi and o < 0) then isMin = false break end
        end
      end
      if isMin then
        local before = 0
        for o = 1, math.ceil(PAL.brakeDist(vTop, vi) / STEP) do
          local vo = VT[idx(i - o)]
          if vo > before then before = vo end
        end
        if before > vi * Cfg.PROMINENCE then St.CORN[#St.CORN + 1] = newCorner(i, before) end
      end
    end
  end
  PAL.layoutCorners()
end

-- A place where the driver keeps lifting off the throttle although the model says the car can hold full throttle
-- (wide corners, kinks). Added as a corner whose speed is what the driver carries there.
function PAL.addLiftCorner(m, vLift)
  local win = math.floor(Cfg.WINDOW_M / STEP)
  for _, c in ipairs(St.CORN) do
    local d = math.abs(c.m - m)
    if math.min(d, St.N - d) <= win then return nil end
  end
  local c = newCorner(m, PAL.topSpeed())
  c.lift, c.liftV = true, vLift
  -- the grip that makes vLift the limit at the tightest point around it
  local need = 0
  for o = -8, 8 do
    local i = idx(m + o)
    local kv, bank = PAL.KV and PAL.KV[i] or 0, PAL.bankTmp and PAL.bankTmp[i] or 0
    need = math.max(need, (K[i] * vLift * vLift - bank) / (latAcc(vLift) + latAcc(0) / G * vLift * vLift * kv))
  end
  c.mult = math.max(0.1, math.min(1, need))
  St.CORN[#St.CORN + 1] = c
  PAL.layoutCorners()
  return c
end

function PAL.dropLiftCorners()
  local keep = {}
  for _, c in ipairs(St.CORN) do if not c.lift then keep[#keep + 1] = c end end
  if #keep ~= #St.CORN then St.CORN = keep PAL.layoutCorners() end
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
-- limit AND your own best real time while following the AI line, by 1% and in two passes: one pass can be faster just
-- because it came in faster. And only where the grip limits the car (PAL.gripLimited): on a straight or a flat-out kink
-- the time comes from the exit of the corner before, not from where you drive, and the line picked up zig-zags there.
-- It also has to carry at least the same speed with LESS sideways force than your best pass on the app's line: that is
-- what a wider, rounder path looks like. Less force alone isn't enough, driving slower gives that too.
-- Lock the line (S.lockLine): the shape stays as it is, the speeds keep learning.
function PAL.gripLimited(c)
  local a, b = VPA[c.m], VTA[c.m]      -- the speed it can arrive at, and the one the corner allows
  return a and b and a >= b * 0.97 or false
end

PAL.OWN_GAIN = 0.01
PAL.OWN_G = 0.98          -- sideways force of the pass against the reference one
local function judgeLine(c, p)
  c.aiVirtT = aiVirtualTime(c)
  if S.lockLine then return nil end
  if p.maxDev <= OWN_MAX_DEV then
    if c.aiBestT <= 0 or p.t < c.aiBestT then c.aiBestT = p.t end
    if (p.latG or 0) > 0 and (not c.aiG or p.minV > c.aiV) then c.aiG, c.aiV = p.latG, p.minV end
    if c.useOwn and p.t < c.ownT then
      c.useOwn = false
      return string.format('C%d: AI line is faster again (%.2f s), switched back', c.id, p.t)
    end
    return nil
  end
  local wider = c.aiG and (p.latG or 0) > 0 and p.minV >= c.aiV and p.latG <= c.aiG * PAL.OWN_G
  if wider and PAL.gripLimited(c) and c.aiBestT > 0 and p.t < c.aiVirtT and p.t < c.aiBestT * (1 - PAL.OWN_GAIN) and (not c.useOwn or p.t < c.ownT) then
    if not c.useOwn and not c.ownSeen then
      c.ownSeen = true       -- the first time it is only noted
      return nil
    end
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

-- Corner multiplier after carrying v through it (1% over what that takes), from the one it had. Only LRN.CORNER of the
-- way per pass: the braking point is learned at once, the corner speed little by little (it also comes from the path the
-- car took, so one pass says less about it).
LRN.CORNER = 0.4
function LRN.raised(c, m0, v)
  -- far over the line (7% more speed and up) it is the car model that is wrong, not the path: all of it at once
  local over = v / math.max(1, c.shown and c.shown.v or v) - 1
  local share = LRN.CORNER + (1 - LRN.CORNER) * math.max(0, math.min(1, (over - 0.02) / 0.05))
  return math.max(m0, m0 + (math.min(LRN.brakeTop() > LRN.BRAKE_TOP and 2.0 or 1.50, PAL.need(c, v) * 1.01) - m0) * share)
end

-- How much harder than the line the car braked for this corner: the middle value over the points of the ramp where it was
-- above the line. It used to be the single highest one, also right before the apex, where the line hardly brakes any more
-- and a car a few km/h over it looked like braking 50% harder (spa, lotus_exos_125: x1.500 in a corner taken 15 km/h under
-- the line). A pass that took the corner well under the line's speed says nothing: it braked for a slower corner.
-- A car whose data was not understood may lack much more than that.
LRN.BRAKE_TOP, LRN.BRAKE_TOP_BAD = 1.3, 2.0
function LRN.brakeTop()
  local i = St.model and St.model.info
  return i and (i.aeroBad or i.generic) and LRN.BRAKE_TOP_BAD or LRN.BRAKE_TOP
end
function LRN.brakeFactor(c, p, t0)
  if p.minV < t0 * 0.93 then return 1 end
  local qs = {}
  for k = -c.zsOff, -1 do
    local vk, vpj = p.vrec[k], VP[idx(c.m + k)]
    local den = vpj * vpj - t0 * t0
    -- slowest after the apex: the braking took that much longer than the line's
    local far = (p.minK or 0) > 0 and -k / (p.minK - k) or 1
    if vk and vpj > t0 * 1.2 and den > 100 and vk > vpj then qs[#qs + 1] = (vk * vk - p.minV * p.minV) / den * far end
  end
  if #qs < 4 then return 1 end
  table.sort(qs)
  local q = qs[math.floor((#qs + 1) / 2)] * S.brakeSafety
  if not p.hard then return q end
  -- never more than the car really braked; nothing if that can't be told
  return math.max(1, math.min(q, LRN.braked(c, p, t0, true) or 1))
end

-- What the line brakes at point k of corner c at speed v, without what the corner learned and without margins: as in
-- profile.lua, with the grip the curve takes and what a dip or a crest changes.
function LRN.asked(c, k, v)
  local i = idx(c.m + k)
  local kv, gm = PAL.KV and PAL.KV[i] or 0, GM[i] or 1
  local lat = (latAcc(v) + latAcc(0) / G * v * v * kv) * gm + (PAL.bankTmp and PAL.bankTmp[i] or 0)
  return math.max(0, (brakeAcc(v) + brakeAcc(0) / G * v * v * kv) * PAL.profile.circle(K[i] or 0, v, lat))
end

-- How hard the car braked, at the limit (full pedal, or a tyre sliding), against what the line asks for at those speeds.
-- nil: not enough braking at the limit to tell. any: all the braking counts, at the limit or not, and a shorter one will do.
function LRN.braked(c, p, t0, any)
  local h = p.hard
  if not h then return nil end
  local k1, k2
  for k = -c.zsOff, 0 do
    if (h[k] or any and h[k] ~= nil) and (p.vrec[k] or 0) > t0 * 1.15 then k1 = k1 or k k2 = k end
  end
  if not k1 then return nil end
  k1 = k1 + 3                                          -- the pedal going down
  if k2 - k1 < (any and 5 or 10) or not p.vrec[k1] then return nil end
  local n, held, ask, slope, dist = 0, 0, 0, 0, 0
  for k = k1, k2 do
    local v = p.vrec[k]
    if k < k2 then dist = dist + D[idx(c.m + k)] end
    if v then
      n, held = n + 1, held + (h[k] and 1 or 0)
      ask = ask + LRN.asked(c, k, v) * (c.bmult or 1)
      slope = slope + G * (PAL.SN and PAL.SN[idx(c.m + k)] or 0)
    end
  end
  if held < 0.8 * n and not any then return nil end
  local a = (p.vrec[k1] ^ 2 - p.vrec[k2] ^ 2) / (2 * math.max(1, dist)) - slope / n
  return a / math.max(0.1, ask / n)
end

-- The car did not make the corner: it was still slowing down `past` points after the apex (just a wide line is not that),
-- and it came to almost a stop or was LRN.WIDE m or more outside the line at the apex. With
-- a big run-off no wheel leaves the track, so this is not an "off", and a car that flies past the apex looks fast.
-- (Road America's T5: it went straight on, was taught 60% to 100% more braking, and the marker came later every lap.)
LRN.WIDE = 3.5
function LRN.missed(c, p, t0, past)
  if (p.minK or -1) < past then return false end
  if p.minV < t0 * 0.5 then return true end
  local a, b, d = P[idx(c.m - 8)], P[c.m], P[idx(c.m + 8)]
  local turn = (d.x - 2 * b.x + a.x) * SAX[c.m] + (d.z - 2 * b.z + a.z) * SAZ[c.m]      -- > 0: towards the + side
  if math.abs(turn) < 0.25 then return false end
  local out = 0
  for k = -2, 6 do out = math.max(out, (p.rec[k] or 0) * (turn > 0 and -1 or 1)) end
  return out >= LRN.WIDE
end

-- The braking factor also goes down. Missed the corner: at once, to what the car really braked, at least 5%. Braking at
-- the limit and slowing down less than the line asks: after two passes, to the better of them. Three passes in a row
-- starting to brake 15 m or more before the line: a third of what was learned over the model goes away.
-- Returns true if it changed.
LRN.BRAKE_LOW = 0.7
function LRN.brakeDown(c, p, t0, missed)
  local b0, b = c.bmult or 1, nil
  local r = LRN.braked(c, p, t0)
  if missed then
    b, c.softR = b0 * math.min(0.95, r or 1), nil
  elseif r and r < 0.97 then
    if c.softR then b, c.softR = b0 * math.max(r, c.softR), nil else c.softR = r end
  elseif r then
    c.softR = nil
  end
  if not b and b0 > 1 and p.brakeK then
    local top, kl = 0, nil
    for k = -c.zsOff, 0 do top = math.max(top, VP[idx(c.m + k)] or 0) end
    for k = -c.zsOff, 0 do if (VP[idx(c.m + k)] or 0) >= top * 0.998 then kl = k end end
    c.early = kl and (kl - p.brakeK) * STEP >= 15 and (c.early or 0) + 1 or 0
    if c.early >= 3 then b = 1 + (b0 - 1) * 0.66 end
  end
  if not b then return false end
  b = math.max(LRN.BRAKE_LOW, b)
  if b >= b0 - 1e-4 then return false end
  c.bmult = b
  Log.write('info', string.format('C%d: %s, braking now x%.3f (it was x%.3f%s)', c.id,
    missed and 'too late for the corner' or r and r < 0.97 and 'the car brakes less than the line asks' or 'you brake earlier than the line',
    b, b0, r and string.format(', the car did %.0f%% of it', r * 100) or ''))
  return true
end

-- The corner speed also goes down without an off: two passes in a row slower than the line although the tyres were at their
-- limit there (two of them past 90% of their slip peak). It only ever went up in clean passes, so a speed learned too high
-- stayed for good. True if it changed.
function LRN.cornerDown(c, p, t0)
  if p.minV >= t0 * 0.97 then c.slowV = nil return false end
  if p.minV < t0 * 0.75 or not p.lim or not p.minK then return false end
  local n, at = 0, 0
  for k = p.minK - 3, p.minK + 3 do
    if p.vrec[k] then n, at = n + 1, at + (p.lim[k] and 1 or 0) end
  end
  if n < 3 or at < 0.6 * n then return false end
  local v = c.slowV
  c.slowV = p.minV
  if not v then return false end
  v, c.slowV = math.max(v, p.minV), nil
  local m0, m1 = c.mult, math.max(math.min(0.70, c.mult), PAL.need(c, v) * 1.01)
  if m1 >= m0 - 1e-3 then return false end
  c.mult = m1
  Log.write('info', string.format('C%d: %.0f km/h is what the car holds, not %.0f: speed now x%.3f (it was x%.3f)', c.id, v * 3.6, t0 * 3.6, m1, m0))
  return true
end

-- Takes back what pass p taught corner c since the apex
function LRN.undo(c, p)
  local pd = c.pend
  if pd and pd.pass == p then c.mult, c.bmult, c.pend = pd.m0, pd.b0, nil return true end
  return false
end

function LRN.cut(c, crash)
  c.mult = math.max(math.min(0.70, c.mult), c.mult * (1 - (crash and PAL.CRASH_CUT or PAL.OFF_CUT)))
  c.cool = PAL.COOL
end

-- A pass that is not going to be judged (back to the pits, a restart, a replay): what it taught at the apex goes too, and
-- an off still counts.
function PAL.dropPass()
  local p = St.pass
  St.pass = nil
  if not p then return end
  local back, bad = LRN.undo(p.c, p), p.valid and (p.off or p.spin)
  if bad then
    LRN.cut(p.c, p.crash)
    p.c.last = p.crash and 'crash' or (p.spin and 'spin' or 'off track')
  end
  if back or bad then PAL.later() St.hooks.saveLearning() end
end

-- Starts (or restarts) the provisional update of corner c from what pass p has shown. True if it changed.
function LRN.provisional(c, p)
  local t0, m0, b0 = VT[c.m], c.mult, c.bmult or 1
  if LRN.missed(c, p, t0, 0) then return false end
  local m1, b1 = m0, b0
  local r = p.minV / t0
  if r >= 1.0 then m1 = LRN.raised(c, m0, p.minV) end
  local q = LRN.brakeFactor(c, p, t0)
  if q > 1.02 then
    local s = c.shown
    b1 = math.max(b0, math.min(LRN.brakeTop(), s and s.bm * q * s.brk / math.max(0.1, brakeAcc(s.v)) or b0 * q))
  end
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

-- Lap completed: everything pending is confirmed, except the corner being driven. True if there was anything.
function LRN.confirmAll(except)
  local any = false
  for _, c in ipairs(St.CORN) do
    if c.pend and c ~= except then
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
  -- the timed stretch depends on the car model: times over another stretch can't be compared
  local len = c.zsOff + c.zeOff
  if c.tLen and c.tLen ~= len then
    local f = len / c.tLen
    c.ownT = c.ownT * f
    if math.abs(f - 1) > 0.03 then
      c.bestT, c.baseSum, c.baseN, c.lastT, c.aiBestT = 0, 0, 0, 0, 0
    else
      c.bestT, c.baseSum, c.lastT, c.aiBestT = c.bestT * f, c.baseSum * f, c.lastT * f, c.aiBestT * f
    end
  end
  c.tLen = len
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
      -- the line's slowest point within this corner's own reach (the zone start can sit on the previous corner's exit,
      -- where the old search stopped early: Spa C11 logged 154 km/h and 4th for a 112 km/h, 3rd gear corner)
      local vLine = VP[c.m]
      for o = -(c.infL or 0), (c.infR or 0) do vLine = math.min(vLine, VP[idx(c.m + o)]) end
      local gLine, rLine = St.model.gearFor(vLine)
      local gYou, rYou = St.model.gearFor(p.minV)
      Log.write('gear', string.format('C%d: marker %s (line apex %.0f km/h, %.0f rpm) | you: min %.0f km/h, in gear %s | model at your min: %s (%.0f rpm) | learned: corner x%.3f, braking x%.3f%s',
        c.id, tostring(gLine), vLine * 3.6, rLine or 0, p.minV * 3.6, tostring(p.gear), tostring(gYou), rYou or 0, c.mult, c.bmult or 1,
        (p.off or p.spin) and ' | off/spin' or ''))
    end)
  end
  local before = brakeShift(c)
  c.passes = c.passes + 1
  if p.traffic then
    c.last = 'traffic'   -- other cars on track: this pass doesn't change the speed; the lateral line still learns
    if p.off or p.spin then LRN.undo(c, p) else c.clean = c.clean + 1 end   -- it still was a clean pass
  elseif p.off or p.spin then
    LRN.undo(c, p)
    LRN.cut(c, p.crash)
    c.last = p.crash and 'crash' or (p.spin and 'spin' or 'off track')
    if p.crash then
      Log.write('info', string.format('C%d: crash in the corner: speed now x%.3f, no upward learning for the next %d clean passes',
        c.id, c.mult, PAL.COOL))
    end
  elseif LRN.missed(c, p, c.pend and c.pend.pass == p and c.pend.t0 or target, 5) then
    LRN.undo(c, p)
    LRN.brakeDown(c, p, target, true)
    c.last = 'too late'
  elseif (c.cool or 0) > 0 then
    -- after an incident the corner does not learn upward for a couple of clean passes
    c.cool = c.cool - 1
    c.clean = c.clean + 1
    c.last = 'cooling'
  else
    c.clean = c.clean + 1
    if p.minV > c.bestV then c.bestV = p.minV end
    -- maybe provisional since the apex: judged again, with the real minimum of the whole corner
    LRN.undo(c, p)
    local done = LRN.provisional(c, p)
    local slower = not done and LRN.cornerDown(c, p, target)
    if done then c.slowV = nil end
    if not done and LRN.brakeDown(c, p, target, false) then
      c.last = 'brakes earlier'
    elseif slower then
      c.last = 'slower'
    elseif not done then
      -- corner speed goes with sqrt(grip), so a faster pass jumps the corner straight to the speed carried
      -- (+1%) and the line is updated at the next point, not lap by lap
      local r = p.minV / target
      if r >= 0.97 then
        c.last = 'at limit'
      else
        c.last = 'clean'
      end
    end
  end
  -- a pass that taught the corner something is watched for a while after the corner (see PAL.watchStep)
  if not (p.off or p.spin or p.traffic) and p.snap and (c.mult ~= p.snap.mult or c.bmult ~= p.snap.bmult or c.pend ~= p.snap.pend) then
    PAL.watch = { c = c, snap = p.snap, left = PAL.WATCH_M }
  else
    PAL.watch = nil
  end
  if lineMsg then applyLines() end
  PAL.later()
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

-- Something went wrong this frame: a hit (wall or car), all four wheels off the track, or the car pointing away
-- from where it goes. Returns 'crash', 'off track', 'spin' or nil. collidedWith: -1 no collision, 0 the track, >0
-- another car. The track is also the ground and the kerbs: a low car touching a kerb at oschersleben's C9 was taken for a
-- crash lap after lap, with no time lost, and the corner lost 8% each time. So a touch is a crash only if the car's
-- velocity changes, within 0.12 s, by more than its tyres can do.
function PAL.hitStep(car)
  local H = PAL.hits or { t = 0, at = -9, said = -99, q = {} }
  PAL.hits = H
  H.t = H.t + St.frameDt
  local vel = field(car, 'velocity')
  local x, z = vel and vel.x or St.v, vel and vel.z or 0
  local q = H.q
  q[#q + 1] = { H.t, x, z }
  while #q > 2 and H.t - q[2][1] >= 0.12 do table.remove(q, 1) end
  local cw = field(car, 'collidedWith')
  if cw == 0 and (field(car, 'collisionDepth') or 0) > 0 then
    if H.t - H.at > 0.2 then H.new = true end
    H.at = H.t
  end
  local tyres = math.max(latAcc(St.v), brakeAcc(St.v))
  local jump = math.sqrt((x - q[1][2]) ^ 2 + (z - q[1][3]) ^ 2)
  H.crash = H.t - H.at < 0.2 and jump > 1 + 1.5 * tyres * (H.t - q[1][1])
  if H.crash then H.new = nil end
  if H.new and H.t - H.at >= 0.2 then
    H.new = nil
    if H.t - H.said > 20 then
      H.said = H.t
      Log.write('info', string.format('touched the ground or a kerb at %.2f km without losing speed: not a crash', St.ci * STEP / 1000))
    end
  end
end

function PAL.incident(car)
  local cw = field(car, 'collidedWith')
  if (type(cw) == 'number' and cw > 0) or (PAL.hits and PAL.hits.crash) then return 'crash' end
  local wo = field(car, 'wheelsOutside')
  if type(wo) == 'number' and wo >= 4 then return 'off track' end
  if St.v > 11 then
    local look, vel = field(car, 'look'), field(car, 'velocity')
    if look and vel then
      local ll = math.sqrt(look.x * look.x + look.z * look.z)
      local vl = math.sqrt(vel.x * vel.x + vel.z * vel.z)
      if ll > 1e-3 and vl > 1e-3 and (look.x * vel.x + look.z * vel.z) / (ll * vl) < 0.82 then return 'spin' end
    end
  end
  return nil
end

-- After a corner passed cleanly, the car is watched for the next WATCH_M metres (or until the next corner's zone
-- starts: its own pass judges from there). A hit, an off or a spin in that stretch means the corner was not really
-- clean: what the pass taught is taken back, the corner loses a bit of speed and does not learn upward for its next
-- two clean passes (c.cool).
PAL.WATCH_M = 150
PAL.CRASH_CUT, PAL.OFF_CUT, PAL.COOL = 0.08, 0.04, 2

function PAL.watchStep(car)
  local w = PAL.watch
  if not w then return end
  if St.pass and St.pass.c ~= w.c then PAL.watch = nil return end
  w.left = w.left - St.v * St.frameDt
  if w.left <= 0 then PAL.watch = nil return end
  local why = PAL.incident(car)
  if not why then return end
  PAL.watch = nil
  local c, s = w.c, w.snap
  c.mult, c.bmult, c.pend = s.mult, s.bmult, s.pend
  LRN.cut(c, why == 'crash')
  c.last = why
  PAL.later()
  saveLearning()
  setMsg(string.format('C%d: %s after the corner, learning taken back', c.id, why))
  Log.write('info', string.format('C%d: %s %.0f m after the corner: pass learning undone, speed now x%.3f', c.id, why, PAL.WATCH_M - w.left, c.mult))
end

-- Lifts: at the car's top speed, where the model says no corner holds it back (the corner speed is above what the car
-- can reach), the driver comes off the throttle without braking, the car slows down, and the driver gets back on it.
-- Seen in two different laps at the same place, it is a corner the model does not know (wide corners, kinks): it is
-- added as a corner whose speed is what the driver carries there (PAL.addLiftCorner), kept in the learning file.
-- LIFT_GAS is the same "full throttle" as the acceleration learning. The driver must be within the safety margin
-- (S.safety) of the car's top speed and slowing down, so a gamepad that never gives 100%, a slow lap or an out lap do
-- not count as lifts.
PAL.LIFT_GAS = 0.95
PAL.liftEv = {}

function PAL.confirmLift(ev)
  local win = math.floor(Cfg.WINDOW_M / STEP)
  local sumM, sumV, n, lapsSeen = 0, 0, 0, {}
  local keep = {}
  for _, e in ipairs(PAL.liftEv) do
    local d = math.abs(e.m - ev.m)
    if math.min(d, St.N - d) <= win then
      sumM, sumV, n = sumM + ((e.m - ev.m + St.N / 2) % St.N - St.N / 2), sumV + e.v, n + 1      -- across the finish line too
      lapsSeen[e.lap] = true
    else
      keep[#keep + 1] = e
    end
  end
  local laps = 0
  for _ in pairs(lapsSeen) do laps = laps + 1 end
  if laps < 2 then return end
  PAL.liftEv = keep
  local c = PAL.addLiftCorner(idx(ev.m + math.floor(sumM / n + 0.5)), sumV / n)
  if c then
    PAL.later()
    saveLearning()
    setMsg(string.format('C%d: lift corner learned (%.0f km/h)', c.id, c.liftV * 3.6))
    Log.write('info', string.format('lift corner learned at %.2f km: you carry %.0f km/h where the model had full throttle (%d lifts in %d laps)',
      c.km, c.liftV * 3.6, n, laps))
  end
end

function PAL.liftStep(car)
  local gas, brk = field(car, 'gas'), field(car, 'brake')
  local cur = PAL.liftCur
  local i = St.ci
  if type(gas) ~= 'number' or type(brk) ~= 'number' or not i or #St.CORN == 0 or field(car, 'isInPitlane') then
    PAL.liftCur = nil
    return
  end
  local vTop = PAL.topSpeed()
  local liftHere = gas < PAL.LIFT_GAS and brk < 0.05 and VT[i] >= vTop and St.v >= math.min(0.95, S.safety) * vTop and St.accSmooth < 0
  if liftHere then
    if not cur then
      cur = { i0 = i, minV = St.v, mi = i, lap = PAL.lapNo or 0 }
      PAL.liftCur = cur
    end
    if St.v < cur.minV then cur.minV, cur.mi = St.v, i end
    cur.last = i
  elseif cur then
    PAL.liftCur = nil
    -- throttle back on without braking, after covering at least one point: a lift, not a pedal flicker
    if gas >= PAL.LIFT_GAS and brk < 0.05 and fwdSteps(cur.i0, cur.last or cur.i0) >= 1 then
      local ev = { m = cur.mi, v = cur.minV, lap = cur.lap }
      PAL.liftEv[#PAL.liftEv + 1] = ev
      if #PAL.liftEv > 200 then table.remove(PAL.liftEv, 1) end
      PAL.confirmLift(ev)
    end
  end
end

local function trackLearning(car)
  PAL.hitStep(car)
  if #St.CORN == 0 then prevCi = St.ci return end
  -- finish line crossed: what was learned this lap is confirmed
  if prevCi and prevCi > St.N * 0.9 and St.ci < St.N * 0.1 then PAL.lapNo = (PAL.lapNo or 0) + 1 end
  if prevCi and prevCi > St.N * 0.9 and St.ci < St.N * 0.1 and LRN.confirmAll(St.pass and St.pass.c) then
    PAL.later()
    saveLearning()
    setMsg('Lap complete: learning confirmed')
  end
  if prevCi then
    local d = fwdSteps(prevCi, St.ci)
    if d > 40 and d < St.N - 5 then PAL.dropPass() end
    -- a sector split crossed: pending updates gain weight
    local spl = LRN.splits()
    if #spl > 0 and d > 0 and d < 20 then
      for _, s in ipairs(spl) do
        local ds = fwdSteps(prevCi, s)
        if ds >= 1 and ds <= d then
          if LRN.advance(St.pass and St.pass.c, LRN.sectorStep(#spl)) then
            PAL.later()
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
    if St.pass.valid and off > 0 and off <= c.zeOff + 20 then evaluatePass(St.pass) St.pass = nil end
    PAL.dropPass()
  end
  if not St.pass and z and not inPit then
    local c = St.CORN[z]
    local back = fwdSteps(St.ci, c.m)
    St.pass = { c = c, valid = back >= c.zsOff - 15 and back <= c.zsOff and St.v > 8,      -- from its start: not from the exit of the pits, past the apex
      minV = 1e9, off = false, spin = false,
      timing = false, t = 0, rec = {}, vrec = {}, maxDev = 0,
      snap = { mult = c.mult, bmult = c.bmult, pend = c.pend } }     -- what the corner was before this pass taught it anything
  end
  if St.pass then
    -- a car on track during this pass (it can appear mid-corner): no speed learning from it, the lateral line still learns
    if S.soloOnly and PAL.othersOnTrack() > 0 then St.pass.traffic = true end
    -- speed at every point of the zone (for the braking factor), and the apex: the provisional update
    local ka = fwdSteps(St.pass.c.m, St.ci)
    if ka > St.N / 2 then ka = ka - St.N end
    St.pass.vrec[ka] = St.v
    local ped = field(car, 'brake') or 0
    local slip, slip2 = 0, 0                   -- the two tyres that slide most
    local wh = field(car, 'wheels')
    for w = 0, 3 do
      local s = wh and field(wh[w], 'ndSlip')
      if type(s) == 'number' then
        if s > slip then slip, slip2 = s, slip elseif s > slip2 then slip2 = s end
      end
    end
    St.pass.lim = St.pass.lim or {}
    St.pass.lim[ka] = slip2 >= 0.9
    if ped > 0.3 then
      local p = St.pass
      p.brakeK = p.brakeK or ka
      p.hard = p.hard or {}
      p.hard[ka] = ped >= 0.9 or slip >= 0.9
    end
    if ka >= 0 and not St.pass.apex then
      St.pass.apex = true
      if St.pass.valid and not St.pass.traffic and not (St.pass.off or St.pass.spin) and St.pass.minV < 1e8
          and (St.pass.c.cool or 0) == 0 then
        local changed = LRN.provisional(St.pass.c, St.pass)
        local adv = #LRN.splits() == 0 and LRN.advance(St.pass.c)   -- no sectors: the next apexes are the checkpoints
        if changed or adv then
          PAL.later()
          if changed then setMsg(string.format('C%d: faster than the line, learning it', St.pass.c.id)) end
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
    -- the highest sideways force of the pass, averaged over ~0.3 s so a kerb doesn't count
    local acc = field(car, 'acceleration')
    if acc and not paused then
      local p = St.pass
      p.latAvg = (p.latAvg or 0) + (math.abs(acc.x) - (p.latAvg or 0)) * math.min(1, St.frameDt / 0.3)
      if p.timing and p.latAvg > (p.latG or 0) then p.latG = p.latAvg end
    end
    if St.v < St.pass.minV then St.pass.minV, St.pass.minK = St.v, ka St.pass.gear = field(car, 'gear') end   -- the gear at the slowest point, for carline.log
    local why = PAL.incident(car)
    if why == 'off track' then St.pass.off = true
    elseif why == 'spin' then St.pass.spin = true
    elseif why == 'crash' then St.pass.off, St.pass.crash = true, true end
    if inPit then St.pass.valid = false end
  end
  PAL.watchStep(car)
  PAL.liftStep(car)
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

-- Can your own line in corner c be driven as fast as the line it replaces? Joining it to the rest of the line can bend
-- it: at fn_imola's C6, a flat-out kink, a pass 1.5 m to the side won by milliseconds in a stretch of 1 s, and the S
-- that brought the line there and back asked for 177 km/h instead of 252. Fine if it is no more curved than the other
-- line, or if the car's grip holds it at the other line's slowest speed there.
function PAL.ownLineFits(c)
  local n = #c.own
  local kOwn, kBase, v, need = 0, 0, math.huge, 0
  local extra = math.floor(20 / STEP)
  for t = 1 - extra, n + extra do
    local i = idx(c.m + c.ownStart + t - 1)
    kOwn, kBase = math.max(kOwn, K[i] or 0), math.max(kBase, KA[i] or 0)
    need = math.max(need, (K[i] or 0) / (GM[i] or 1))
    v = math.min(v, VPA[i] or 0)
  end
  if kOwn <= kBase * 1.04 then return true end
  return v > 1 and need * v * v * 0.96 <= latAcc(v)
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
  local dropped = false
  for _, c in ipairs(St.CORN) do
    if c.useOwn and c.own and not (PAL.gripLimited(c) and PAL.ownLineFits(c)) then
      c.useOwn, dropped = false, true
      Log.write('info', string.format('C%d: your line is not used, it would make the corner slower', c.id))
    end
  end
  if dropped then return applyLines() end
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

-- The points around the start/finish line may have been moved to even them out (LineOpt.evenSeam). The game's progress (0
-- to 1) at point i, and the point (with decimals) at a progress.
local function progressAt(i)
  local s = PAL.seam
  local k = s and ((i - s.from) % St.N) + 1
  local u = k and s.u[k] or i
  return ((u - 1) / St.N) % 1
end
function PAL.pointAt(sp)
  local x, s = sp * St.N + 1, PAL.seam
  if not s then return x end
  local n, u = #s.u, x < s.from - 1 and x + St.N or x
  if u >= s.u[n] or u <= s.u[1] then return x end
  local a, b = 1, n
  while b - a > 1 do
    local mid = math.floor((a + b) / 2)
    if s.u[mid] <= u then a = mid else b = mid end
  end
  x = s.from + a - 1 + (u - s.u[a]) / math.max(1e-6, s.u[b] - s.u[a])
  return x >= St.N + 1 and x - St.N or x
end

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
  do
    local x, y, z = {}, {}, {}
    for i = 1, St.N do x[i], y[i], z[i] = PA[i].x, PA[i].y, PA[i].z end
    local gap = (PA[1] - PA[St.N]):length()
    PAL.open = gap >= 50 * STEP       -- point to point: the end does not join the start
    PAL.seam = not PAL.open and LineOpt.evenSeam(x, y, z, St.N) or nil
    if PAL.seam then
      for i = 1, St.N do PA[i] = vec3(x[i], y[i], z[i]) end
      Log.write('info', string.format('start/finish: %.2f m between the last point and the first (step %.2f m), evened out', gap, spread / (St.N - 1)))
    end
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
    local ok, s = pcall(ac.getTrackAISplineSides, progressAt(i))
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

  -- Walls. The AI side distances can reach past a wall (street circuits: the AI edge drawn on the run-off behind the
  -- barrier), and the line then ran under it. From each AI point a ray goes sideways along the road surface, at the
  -- car's centre-of-gravity height (where the car meets a wall): if it hits a steep surface (a wall, not the road or a
  -- banking, whose normal points up) before the AI edge, that side ends at the wall.
  -- Next to a wall the line keeps S.wallClear between the car and the wall instead of S.edge (a painted edge or a
  -- kerb can be touched, a wall can't), so the ray also looks that much past the AI edge.
  local hCar = (St.model and St.model.info.h) or 0.4
  local extra = math.max(0, (S.wallClear or 0.5) - S.edge)
  local down, walls, cut = vec3(0, -1, 0), 0, 0
  for i = 1, St.N do
    local hp, hn = vec3(), vec3()
    local ok, hit = pcall(physics.raycastTrack, PA[i] + vec3(0, 3, 0), down, 8, hp, hn)
    if ok and type(hit) == 'number' and hit >= 0 and hn:length() > 0.5 then
      local dot = SAXA[i] * hn.x + SAZA[i] * hn.z
      local d = vec3(SAXA[i] - hn.x * dot, -hn.y * dot, SAZA[i] - hn.z * dot)
      local dl = d:length()
      if dl > 0.5 then
        d = d * (1 / dl)
        local o = hp + hn * hCar
        for sign = 1, -1, -2 do
          local k = ((sign > 0) == leftIsPlus) and 1 or 2      -- raw[i][1] is the left edge, [2] the right one
          local len = raw[i][k]
          if len > 0.5 then
            local wp, wn = vec3(), vec3()
            local ok2, w = pcall(physics.raycastTrack, o, d * sign, len + extra, wp, wn)
            if ok2 and type(w) == 'number' and w >= 0 and wn:length() > 0.5 and math.abs(wn.y) < 0.5 then
              local lim = math.max(0, w - extra)
              if lim < len then
                walls = walls + 1
                cut = cut + (len - lim)
                raw[i][k] = lim
              end
            end
          end
        end
      end
    end
  end
  if walls > 0 then
    Log.write('info', string.format('track %s: a wall is closer than the AI edge at %d sides (%.1f m in on average)',
      baseKey, walls, cut / walls))
  end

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

-- Vertical shape of the AI line, per point (same maths as lineopt.lua gets as kv and sn): vertical curvature over the
-- curvature window (1/m, + in a compression) and the slope (sine, + uphill in the driving direction).
function PAL.verticalShape()
  local w = math.max(2, math.floor(8 / STEP + 0.5))
  local raw, kv, sn = {}, {}, {}
  local L = w * STEP
  for i = 1, St.N do
    local ya, yi, yc = PA[idx(i - w)].y, PA[i].y, PA[idx(i + w)].y
    raw[i] = (yc - 2 * yi + ya) / (L * L)
    local t = (yc - ya) / (2 * L)
    if PAL.open and (i <= w or i > St.N - w) then      -- at the ends, only the slope of the road that is there
      local a, b = math.max(1, i - w), math.min(St.N, i + w)
      raw[i], t = 0, (PA[b].y - PA[a].y) / ((b - a) * STEP)
    end
    sn[i] = t / math.sqrt(1 + t * t)
  end
  for i = 1, St.N do
    local s = 0
    for o = -w, w do s = s + raw[idx(i + o)] end
    kv[i] = s / (2 * w + 1)
  end
  -- cross slope (banking) from the road normal under each AI point: rise per metre towards the + side (SAXA, SAZA),
  -- smoothed over the same window. Checked offline against car heights in a race replay (Spa: correlation 0.99).
  local xr, xs = {}, {}
  local down = vec3(0, -1, 0)
  for i = 1, St.N do
    local hp, hn = vec3(), vec3()
    local ok, hit = pcall(physics.raycastTrack, PA[i] + vec3(0, 3, 0), down, 8, hp, hn)
    xr[i] = (ok and type(hit) == 'number' and hit >= 0 and hn:length() > 0.5 and hn.y > 0.5)
      and -(hn.x * SAXA[i] + hn.z * SAZA[i]) / hn.y or 0
  end
  for i = 1, St.N do
    local s = 0
    for o = -w, w do s = s + xr[idx(i + o)] end
    xs[i] = s / (2 * w + 1)
  end
  PAL.KV, PAL.SN, PAL.XS = kv, sn, xs
  PAL.SX, PAL.SZ = SAXA, SAZA      -- the axis XS is measured along (profileInto is defined before these tables)
end

-- Builds the line from the AI line plus sideways offsets (nil = the AI line itself) and everything that depends on it
function finishTrack(offsets)
  PAL.verticalShape()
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
  -- the corners are found on the plain line: with what was learned on the last one in it, they moved or vanished
  PAL.bm = PAL.bm or {}
  for i = 1, St.N do GM[i], PAL.bm[i] = 1, 1 end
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

-- LINE_VERSION goes up when the lap model, the edges or the optimizer change (2: friction circle, per-speed
-- calibration; 3: walls; 4: B-spline nudges; 5: vertical curvature and slope; 6: banking;
-- 7: polish pass against zig-zags; 8: a wavy line costs time, by the Smoothing slider;
-- 9: no bend at the start/finish line; 10: wide nudges, for corner exits;
-- 11: no swing after the finish line where the game leaves a gap there):
-- a line from an older version is computed again from scratch (starting the tuning from the old line kept it worse
-- than a fresh least-curvature line: Miami 117.6 s against 116.99 s).
local LINE_VERSION = 11

-- Smoothing slider (0..1): what lineopt gets. The cost of a wavy line (M.SMOOTH there: 1, 32 at the middle, 1000) and how
-- far apart the control points are (tol 0.1, 0.2, 0.4 m; at least 10, 15, 20 m).
function PAL.smoothing()
  local x = math.max(0, math.min(1, S.smooth or 0.5))
  return 10 ^ (3 * x), 0.1 * 4 ^ x, 10 + 10 * x
end
local function smoothKey() return math.floor(math.max(0, math.min(1, S.smooth or 0.5)) * 100 + 0.5) end

local function saveLine(n, stage)
  local t = {}
  for i = 1, St.N do t[i] = string.format('%.2f', n[i]) end
  writeFile(linePath(), 'N;' .. St.N .. ';' .. stage .. ';v' .. LINE_VERSION .. ';s' .. (opt.smoothKey or smoothKey()) .. '\n' .. table.concat(t, ','))
end

local function loadLine()
  local text = readFile(linePath())
  if not text then return nil end
  local head, stage, ver, sm, body = text:match('^N;(%d+);?(%a*);?v?(%d*);?s?(%d*)%s*\n(.*)$')
  if tonumber(head) ~= St.N then return nil end
  local n = {}
  for num in body:gmatch('[^,%s]+') do n[#n + 1] = tonumber(num) or 0 end
  if #n ~= St.N then return nil end
  -- edges can move (walls found, wet margin): a line that leaves them is computed again from scratch
  for i = 1, St.N do
    if LO[i] and HI[i] and (n[i] < LO[i] - 0.05 or n[i] > HI[i] + 0.05) then return nil end
  end
  stage = stage ~= '' and stage or 'refined'
  if (tonumber(ver) or 1) < LINE_VERSION then return nil end
  if tonumber(sm) ~= smoothKey() then return nil end      -- made with another Smoothing
  opt.smoothKey = smoothKey()
  return n, stage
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
  local kv, sn, xs = {}, {}, {}
  if not PAL.KV then PAL.verticalShape() end
  for i = 1, St.N do kv[i], sn[i], xs[i] = PAL.KV[i], PAL.SN[i], PAL.XS[i] end
  local smooth, tol, lmin = PAL.smoothing()
  return { N = St.N, step = STEP, px = px, pz = pz, sx = sx, sz = sz, lo = lo, hi = hi, kv = kv, sn = sn, xs = xs,
    open = PAL.open or nil, lat = lat, brk = brk, acc = acc, tableStep = 1, vcap = VCAP, start = start,
    smooth = smooth, tol = tol, lmin = lmin }
end

local function useLine(n, stage)
  opt.line, opt.stage = n, stage
  saveLine(n, stage)
  if S.optimal then finishTrack(n) end
end

local startRefine

-- Stages of a line: 'smooth' (least curvature, at once), 'refined' (the normal tuning, seconds), 'heavy' (a second,
-- slower tuning that only runs in the background worker, never in the main thread; see lineopt.HEAVY).
local function refineDone(n, lapStart, lapOpt, cps, heavy)
  opt.running, opt.co = false, nil
  local before = opt.lapOpt
  opt.lapOpt, opt.cps = lapOpt, cps
  opt.status = 'done'
  PAL.dropOwn = true       -- see loadLearning
  useLine(n, heavy and 'heavy' or 'refined')
  Log.write('info', string.format('line tuned (%s%s) in %.1f s: lap %.3f s, %d control points',
    tostring(opt.mode), heavy and ', second pass' or '', os.clock() - (opt.t0 or os.clock()), lapOpt, cps or 0))
  if heavy then
    if before and before > lapOpt + 0.01 then setMsg(string.format('Line tuned further: %.2f s faster', before - lapOpt)) end
  else
    setMsg(string.format('Line tuned for this car: %.2f s faster than ' .. ((opt.lapAI or 0) > 0 and 'the AI line' or 'before'), math.max(0, ((opt.lapAI or 0) > 0 and opt.lapAI or lapStart or lapOpt) - lapOpt)))
    if opt.mode == 'background' then startRefine(n, true) end
  end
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

function startRefine(from, heavy)
  local input = optimizerInput(from)
  input.heavy = heavy or nil
  opt.running, opt.progress, opt.status, opt.t0 = true, 0, heavy and 'second pass' or 'starting', os.clock()
  opt.run = (opt.run or 0) + 1
  local run = opt.run
  if ac.startBackgroundWorker and not _G.__carlineNoWorker then
    local ok = pcall(ac.startBackgroundWorker, 'lineworker', input, function(err, data)
      if run ~= opt.run then return end
      if err or type(data) ~= "table" or type(data.n) ~= "table" or #data.n ~= St.N then
        if heavy then
          opt.running, opt.status = false, 'done'            -- the second pass is optional: keep the line we have
          Log.write('error', 'background worker failed on the second pass: ' .. tostring(err))
        else
          Log.write('error', 'background worker failed, tuning in the main thread instead: ' .. tostring(err))
          refineInMainThread(input)
        end
      else
        refineDone(data.n, data.lapStart, data.lapOpt, data.cps, heavy)
      end
    end)
    if ok then
      opt.mode = 'background'
      return
    end
  end
  if heavy then opt.running, opt.status = false, 'done' return end   -- no worker: the second pass is skipped
  refineInMainThread(input)
end

-- A line was loaded: carry on from its stage (a smooth one is tuned, a tuned one gets the second pass if a worker exists)
function PAL.continueTuning()
  if not opt.line or opt.stage == 'smooth' then
    startOptimizer()
  elseif opt.stage == 'refined' and ac.startBackgroundWorker and not _G.__carlineNoWorker and opt.hasSides then
    startRefine(opt.line, true)
  else
    opt.status = 'loaded'
  end
end

-- First usable line right away, then the tuned one in the background
function startOptimizer(fromScratch)
  if not opt.hasSides then
    opt.status = 'this track has no edge data'
    return
  end
  if fromScratch or not opt.line then
    PAL.dropOwn = true       -- see loadLearning
    opt.smoothKey = smoothKey()
    local t0 = os.clock()
    local n, lapAI, lapSmooth = LineOpt.run(optimizerInput(nil), 'smooth')
    opt.smoothMs = (os.clock() - t0) * 1000
    opt.lapAI, opt.lapOpt = lapAI, lapSmooth
    Log.write('info', string.format('smooth line in %.1f ms: lap %.3f s (AI line %.3f s)', opt.smoothMs, lapSmooth, lapAI))
    useLine(n, 'smooth')
  end
  startRefine(opt.line)
end

-- Called every frame. The Smoothing slider moved: the line is tuned again once it has been still for a second and a half
-- (the car stopped or not: only the first, quick stage runs here). Then the main-thread fallback of the tuning.
function stepOptimizer()
  local key = smoothKey()
  if key ~= PAL.smoothSeen then PAL.smoothSeen, PAL.smoothAt = key, os.clock() end
  if S.optimal and opt.line and opt.smoothKey and key ~= opt.smoothKey and os.clock() - PAL.smoothAt > 1.5 then
    startOptimizer(true)
  end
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
  profileWorker()        -- started now, so it is there for the first corner
  if S.optimal then
    PAL.continueTuning()   -- no line yet: smooth one now; or tuning was cut short last time: carry on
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
  if not St.ready or not PAL.wetCur then return end
  local now = os.clock()
  local step = PAL.wetStep()
  local newLine = S.optimal and PAL.wetKey(step) ~= PAL.wetCur[2]
  local newRoad = (step >= 1) ~= (PAL.wetCur[1] >= 1)
  if not (newLine or newRoad) or now - (PAL.wetAt or -99) < 20 then return end
  PAL.wetAt = now
  if not newLine then      -- the same line, but the wet and the dry road learn apart (see finishTrack)
    PAL.wetCur[1] = step
    finishTrack(S.optimal and opt.line or nil)
    return
  end
  Log.write('info', string.format('water level changed: line for step %d of 4 (%.2f m between the tyres and the edges)', step, PAL.wetClearAt(step)))
  opt.run, opt.running, opt.co = (opt.run or 0) + 1, false, nil      -- drop any tuning in progress: it was for the old limits
  readSides()
  opt.line, opt.stage = PAL.loadLine()
  opt.lapOpt, opt.lapAI = 0, 0      -- of the other line
  finishTrack(opt.line)
  PAL.continueTuning()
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
  -- a replay moves the car too: nothing may be learned from it
  PAL.replay = field(ac.getSim(), 'isReplayActive') == true
  if PAL.replay then
    PAL.dropPass()
    PAL.watch, St.brakeIn, vPrevAcc, prevCi = nil, nil, nil, nil
    if S.hideReplay then
      St.hudText, St.nextCornerKmh, St.nextCornerDist, PAL.kAhead = '', nil, nil, nil
      return
    end
  end

  -- conditions sample into carline.log every 5 s (only when something changed), to see what the game reports
  local nowC = os.clock()
  if nowC - (Log.condT or -100) > 5 then
    Log.condT = nowC
    pcall(function()
      local sim = ac.getSim()
      local function f(k, d) local x = sim[k] return type(x) == 'number' and string.format(d, x) or 'n/a' end
      local mi = St.modelInputs or {}
      local text = string.format('grip %s wetness %s water %s rain %s | model grip %s (tyre temp x%.2f, wear x%.3f at %d km, air %.2f kg/m3) ',
        f('roadGrip', '%.3f'), f('rainWetness', '%.2f'), f('rainWater', '%.2f'), f('rainIntensity', '%.2f'),
        St.model and St.model.info.gripUsed and string.format('%.3f', St.model.info.gripUsed) or 'none',
        mi.tyreTemp or 1, St.model and St.model.info.tyreWear or 1, mi.tyreKm or 0, mi.airDensity or 1.225)
      -- the clock and the sky always change: on their own they filled the log
      if text == Log.condText then return end
      Log.condText = text
      Log.write('conditions', text .. string.format(' | sky %s night %.0f%% now %.1f | time %s',
        PAL.sky and string.format('%.4f', PAL.sky) or 'n/a', (PAL.night or 0) * 100, PAL.m or 0,
        type(sim.timeTotalSeconds) == 'number' and string.format('%02d:%02d', math.floor(sim.timeTotalSeconds / 3600) % 24,
          math.floor(sim.timeTotalSeconds / 60) % 60) or 'n/a'))
    end)
  end

  local car = ac.getCar(0)
  if not car then return end
  local sp = car.splinePosition or 0
  PAL.spf = PAL.pointAt(sp)                     -- same, as a fractional point index
  St.ci = idx(math.floor(PAL.spf))
  St.v = (car.speedKmh or 0) / 3.6

  if not PAL.replay then Log.guard('car data', function()
    -- learn the car's real acceleration at full throttle
    local gas, brk = field(car, 'gas') or 0, field(car, 'brake') or 0
    if vPrevAcc and St.frameDt > 0.001 then
      local a = (St.v - vPrevAcc) / St.frameDt
      if a > 25 or a < -60 then a = 0 St.accSmooth = 0 end   -- resets / teleports: ignore
      St.accSmooth = St.accSmooth + (a - St.accSmooth) * 0.15
      if gas > 0.95 and brk < 0.05 and St.v > 5 and not field(ac.getSim(), 'isPaused') and not field(car, 'isInPitlane') then
        local b = math.floor(St.v * 3.6 / 10)
        local cur = ACCL[b] or accelAt(St.v)
        -- moves both ways, so one lucky run (slipstream, a downhill) can't stick for good. And never more than
        -- 15% over what the car's own data says, so a bad run can't push it far off.
        -- Without the slope: the profile puts it back.
        local a0 = St.accSmooth + G * (PAL.SN and PAL.SN[St.ci] or 0)
        local nxt = cur + (a0 - cur) * (1 - math.exp(-St.frameDt / 0.33))
        if usingCar() then nxt = math.min(nxt, St.model.accel(St.v) * 1.15) end
        ACCL[b] = nxt
      end
    end
    vPrevAcc = St.v
    if St.v > St.vTopSeen then St.vTopSeen = St.v end
    trackCalibration(car, St.frameDt)
    local okA, newAero = pcall(PAL.trackAero, car, St.frameDt)
    if not okA then PAL.aeroOff = true Log.write('warn', 'aero from the game not available: ' .. tostring(newAero))
    elseif newAero then PAL.later(true) end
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
      if changed then PAL.later(true) end
    end
    if PAL.laterAt then
      local idle = St.v < 2 or field(car, 'isInPitlane') or field(ac.getSim(), 'isPaused')
      if idle then
        local full = PAL.laterFull
        PAL.laterAt, PAL.laterFull = nil, nil
        applyGM()
        if full then recomputeAll() else computeProfile() end
      elseif not PAL.slice and os.clock() - (PAL.sliceT or -99) > PAL.SLICE_GAP then
        local full = PAL.laterFull
        PAL.laterAt, PAL.laterFull = nil, nil
        applyGM()
        PAL.startSlice(full)
      end
    end
    -- between corners and off the brakes: the speeds never change under a braking driver
    if PAL.stepSlice() and not St.pass and (field(car, 'brake') or 0) < 0.05 then
      if PAL.laterAt then      -- something was learned since it was started: it would be shown and corrected right after
        PAL.laterFull = PAL.laterFull or PAL.slice.full
        PAL.slice, PAL.sliceT = nil, nil
      else
        PAL.showSlice()
      end
    end
    -- your best lap (from the game)
    local bl = field(car, 'bestLapTimeMs')
    if type(bl) == 'number' and bl > 10000 and bl ~= PAL.blSeen then
      PAL.blSeen = bl      -- only when it changes: it is the best of the session, maybe from before the rain or a reset
      if St.bestLapMs <= 0 or bl < St.bestLapMs then
        St.bestLapMs = bl
        PAL.later()
        saveLearning()
      end
    end
  end) end
  if not PAL.replay and not Log.guard('learning', trackLearning, car) then St.pass = nil end
  if not Log.guard('line tuning', stepOptimizer) then opt.co, opt.running, opt.status = nil, false, 'error (see log)' end

  local dist = 0
  St.brakeIn = nil
  local maxSteps = math.floor(math.max(S.ahead, 600) / STEP)
  for o = 0, maxSteps do
    local j = idx(St.ci + o)
    if St.v > St.VD[j] then St.brakeIn = dist break end
    dist = dist + D[j]
  end

  -- the first corner ahead, not the slowest one
  local nextC, steps = nil, math.floor(800 / STEP) + 1
  for _, c in ipairs(St.CORN) do
    local o = fwdSteps(St.ci, c.m)
    if o >= 1 and o < steps and not (PAL.open and c.m < St.ci) then nextC, steps = c, o end
  end
  if nextC then
    local dd = 0
    for o = 0, steps - 1 do dd = dd + D[idx(St.ci + o)] end
    St.nextCornerKmh, St.nextCornerDist = VT[nextC.m] * 3.6, dd
  else
    St.nextCornerKmh, St.nextCornerDist = nil, nil
  end

  -- one word per colour of the line just ahead of the car: CLEAR (green), READY (yellow to orange: a
  -- braking zone is coming), BRAKE (red: brake, as late as possible once you are on it)
  local ka = PAL.kAhead
  PAL.kAhead = nil        -- set again by each frame drawn: with the line hidden the HUD froze on the last word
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
  local mn = St.VD[j]
  for k = 1, 300 do
    local x = St.VD[idx(j + k)]
    if x < mn then mn = x elseif x > mn + 2 then break end      -- up again by 7 km/h: what follows is another corner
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
  local VD = St.VD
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
    local r = St.v / VD[j]
    local k
    local flat = false
    if r >= 1 then
      local cp = capV ~= nil and VD[j] >= capV * 0.999
      capRun = (not prevRed and cp) or (prevRed and capRun and cp)
      flat = cp
      runMin = (prevRed and runMin) and math.min(runMin, VD[j]) or VD[j]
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
      if capV and VD[j] >= capV * 0.999 and r > 0.8 then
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
      drawLine(j, S.lineW / 2, math.min(D[j], 4 * STEP) * 1.02, col, h0, h1)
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
  if not St.ready or not S.show or (PAL.replay and S.hideReplay) then return end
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
St.hooks.brakeFactor = LRN.brakeFactor
St.hooks.LRN = LRN                      -- for tools/smoke.lua
St.hooks.gripLimited = PAL.gripLimited
St.hooks.trackLearning, St.hooks.loadLearning, St.hooks.serialize = trackLearning, loadLearning, serialize      -- for tools/smoke.lua
St.hooks.judgeLine = judgeLine      -- for tools/smoke.lua
St.hooks.trackCalibration, St.hooks.applyCalibration = trackCalibration, applyCalibration      -- for tools/smoke.lua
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
