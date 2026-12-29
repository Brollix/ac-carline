-- Smoke test of app\CarLine\CarLine.lua outside the game: mocks the parts of CSP it uses, builds a fake
-- track (a stadium with a hairpin and a fast corner), drives laps and draws the windows.
-- Catches runtime errors (nil values, wrong calls) and prints what the line computed.
-- Needs harness.lua loaded first (global parseIni, parseLut).

-- the game runs LuaJIT, which has math.log10; MoonSharp does not (the night detection needs it)
math.log10 = math.log10 or function(x) return math.log(x) / math.log(10) end
local carId = __smokeCar

-- vectors
local V3 = {}
V3.__index = V3
local function vec3(x, y, z) return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, V3) end
V3.__add = function(a, b) return vec3(a.x + b.x, a.y + b.y, a.z + b.z) end
V3.__sub = function(a, b) return vec3(a.x - b.x, a.y - b.y, a.z - b.z) end
V3.__mul = function(a, k) return vec3(a.x * k, a.y * k, a.z * k) end
function V3:length() return math.sqrt(self.x * self.x + self.y * self.y + self.z * self.z) end
_G.vec3 = vec3
_G.vec2 = function(x, y) return { x = x or 0, y = y or 0 } end
_G.rgbm = function(r, g, b, m) return { r = r, g = g, b = b, mult = m } end
_G.rgb = function(r, g, b) return { r = r, g = g, b = b } end

-- anything not mocked explicitly: a table that accepts any call or field access
local stub = setmetatable({}, { __index = function(t) return t end, __call = function() return nil end,
  __add = function() return 0 end })   -- flags are added together (ui.ColorPickerFlags.NoAlpha + ...)

-- track: straight 600 m, hairpin r=40, straight 600 m, fast corner r=180 (stadium-ish, closed loop)
local SEG = {}
local function addStraight(len) SEG[#SEG + 1] = { len = len, r = nil } end
local function addArc(r, ang) SEG[#SEG + 1] = { len = r * ang, r = r, ang = ang } end
addStraight(600); addArc(40, math.pi * 0.5); addStraight(200); addArc(180, math.pi * 0.5)
addStraight(600); addArc(40, math.pi * 0.5); addStraight(200); addArc(180, math.pi * 0.5)
local TRACK_LEN = 0
for _, s in ipairs(SEG) do TRACK_LEN = TRACK_LEN + s.len end

local function pointAt(t)
  local d = (t % 1) * TRACK_LEN
  local x, z, h = 0, 0, 0
  for _, s in ipairs(SEG) do
    local l = math.min(d, s.len)
    if s.r then
      local a = l / s.r
      x = x + s.r * (math.sin(h + a) - math.sin(h))
      z = z + s.r * (math.cos(h) - math.cos(h + a))
      h = h + a
    else
      x, z = x + l * math.cos(h), z + l * math.sin(h)
    end
    d = d - l
    if d <= 0 then break end
  end
  return vec3(x, 0, z)
end

local function readFile(name) return __readCarData(carId, name) end

local car = {
  speedKmh = 0, splinePosition = 0, gas = 1, brake = 0, compoundIndex = 0, fuel = 30, brakeBias = 0,
  absMode = 0, acceleration = vec3(0, 0, 0), wheelsOutside = 0, bestLapTimeMs = 0,
  position = vec3(0, 0, 0), look = vec3(1, 0, 0), velocity = vec3(1, 0, 0), isInPitlane = false,
}
local function splits(a, b, c) return setmetatable({ [0] = a, b, c }, { __len = function() return 3 end }) end
car.currentSplits, car.lastSplits, car.bestSplits = splits(21000, 0, 0), splits(21400, 30100, 18200), splits(21000, 29800, 18100)
car.previousLapTimeMs = 69700
-- CARLINE_CARS=2 puts another car on track (getCar answers with the same table for any index): speed must not learn
local sim = { trackLengthM = TRACK_LEN, isPaused = false, roadGrip = 0.97, rainWater = tonumber(os.getenv and os.getenv("CARLINE_WET") or "0") or 0, lapSplits = { [0] = 0, 0.33, 0.66 },
  carsCount = tonumber(os.getenv and os.getenv("CARLINE_CARS") or "1") or 1 }
-- CARLINE_SKY=<luminance> gives the game a grey sky of that luminance and CARLINE_CLOCK=<hour> a time of day, to test
-- the night detection (a storm at midday is as dark as a night). CARLINE_NIGHT_MIN / CARLINE_NIGHT_MAX (percent)
-- make the smoke check the "night" figure of the Diagnostics hint at the end.
local skyEnv, clockEnv = tonumber(os.getenv and os.getenv('CARLINE_SKY') or ''), tonumber(os.getenv and os.getenv('CARLINE_CLOCK') or '')
if skyEnv then sim.skyColor = { r = skyEnv, g = skyEnv, b = skyEnv } end
if clockEnv then sim.timeTotalSeconds = clockEnv * 3600 end
local storage = nil

_G.ac = {
  storage = function(defaults) storage = defaults return defaults end,
  getSim = function() return sim end,
  getCar = function() return car end,
  getCarID = function() return carId end,
  getTrackID = function() return 'smoke_track' end,
  getTrackLayout = function() return '' end,
  trackProgressToWorldCoordinate = pointAt,
  getTrackAISplineSides = function() return { x = 6, y = 6 } end,
  isKeyDown = function() return false end,
  getSetupSpinnerValue = function(id, fallback) return fallback end,
  getFolder = function() return '.' end,
  FolderID = stub,
  INIConfig = { carData = function(_, name) return parseIni(readFile(name), readFile) end },
  DataLUT11 = { carData = function(_, name) return parseLut(readFile(name)) end },
}
-- CARLINE_PROTECTED=1: a car whose data.acd can't be read, described as a GT3 by its ui_car.json
local PROTECTED = os.getenv and os.getenv('CARLINE_PROTECTED') == '1'
if PROTECTED then
  ac.INIConfig = { carData = function() return nil end }
  ac.DataLUT11 = { carData = function() return nil end }
end
-- CARLINE_AERO: the game reports ClA 2.8 and CdA 1.0. =bad: the car's aero.ini gives no sensible drag, so those must be
-- used. =good: the file is fine, so it must be used and the game's ignored. =wrong: like bad, but the game's values say
-- lift where the tyres show downforce: the load on the tyres must be used, 15% under.
local AERO = os.getenv and os.getenv('CARLINE_AERO')
if AERO then
  local sign = AERO == 'wrong' and 1 or -1
  local wings = setmetatable({ [0] = { cl = sign * 1.8, cd = 0.6 }, { cl = sign * 1.0, cd = 0.4 } }, { __len = function() return 2 end })
  ac.getCarPhysics = function() return { isAvailable = true, wings = wings } end
  car.mass = 1100
  local wheel = setmetatable({}, { __index = function(_, k)
    if k == 'load' then return (1100 * 9.81 + 0.5 * 1.225 * (car.speedKmh / 3.6) ^ 2 * 2.8) / 4 end
  end })
  car.wheels = { [0] = wheel, wheel, wheel, wheel }
  if AERO ~= 'good' then
    local real = ac.INIConfig.carData
    ac.INIConfig = { carData = function(i, name) if name == 'aero.ini' then return nil end return real(i, name) end }
  end
end
-- CARLINE_BANK=<metres> makes the fake road wavy across z, so the line has banking to follow: the surface is at
-- y = BANK * sin(0.04 * z), a slope of up to 0.04 * BANK per metre (the app reads it with rays 1.5 m to each side
-- of every point; BANK=3 gives 0.12). A plain tilted plane would leave the rays' reach a few metres in, and a
-- shorter wave would change the slope between the AI line and the line a few metres away from it, which real
-- banking, tied to the position along the track, does not do.
local BANK = tonumber(os.getenv and os.getenv('CARLINE_BANK') or '0') or 0
local function roadY(z) return BANK * math.sin(0.04 * z) end
_G.physics = { raycastTrack = function(origin)
  if BANK == 0 then return -1 end
  return origin.y - roadY(origin.z)
end }
-- CARLINE_WORKER=1: a fake background worker for the speed profile (a coroutine with the memory it shares with the app, a
-- step per frame). The line must end up as without it. CARLINE_WORKER=dead: it starts and never answers.
local WORKER = os.getenv and os.getenv('CARLINE_WORKER')
local workerStep = nil
if WORKER then
  local item = setmetatable({}, { __index = function(_, k)
    return function(a, n) return k == 'array' and { array = n } or k == 'key' and { key = a } or 0 end
  end })
  local mems = {}
  ac.StructItem = item
  ac.connect = function(layout)
    local key = layout[1].key
    if not mems[key] then
      local mem = {}
      for k, x in pairs(layout) do
        if k ~= 1 then
          mem[k] = x
          if type(x) == 'table' then
            local arr = {}
            for i = 0, x.array - 1 do arr[i] = 0 end
            mem[k] = setmetatable(arr, { __newindex = function(_, i) error('shared memory: index ' .. tostring(i) .. ' outside ' .. k) end })
          end
        end
      end
      mems[key] = setmetatable(mem, { __newindex = function(_, k) error('shared memory: no field ' .. tostring(k)) end })
    end
    return mems[key]
  end
  ac.startBackgroundWorker = function(name, input, callback)
    if name ~= 'profileworker' then callback('not in this test') return end
    local co = coroutine.create(function()
      worker = { input = input }
      os.sleep = function() coroutine.yield() end
      dofile(__appDir .. '/profileworker.lua')
    end)
    workerStep = function()
      if WORKER == 'dead' and ac.connect(require('profile').layout(input.N, input.top)).req > 0 then return end
      local ok, err = coroutine.resume(co)
      if not ok then error('profile worker: ' .. tostring(err)) end
    end
  end
end
local circles = 0   -- brake markers drawn this frame
local bankQuads, bankCapture = {}, false
_G.render = setmetatable({ quad = function(a, b)
  -- the first two corners of the Line style's strip sit at the same distance along it, one on each side
  if bankCapture then bankQuads[#bankQuads + 1] = { a.y, a.z, b.y, b.z } end
end, circle = function() circles = circles + 1 end }, { __index = function() return stub end })
local uiCalls, texts = 0, {}
_G.ui = setmetatable({
  tabBar = function(_, f) f() end,
  tabItem = function(_, f) f() end,
  treeNode = function(_, a, b) (b or a)() end,   -- sections are open
  getCursor = function() return vec2(0, 0) end,
  availableSpaceX = function() return 400 end,
  slider = function(_, v) return v, false end,
  checkbox = function() return false end,
  button = function() return false end,
  text = function(s) uiCalls = uiCalls + 1 texts[#texts + 1] = tostring(s) end,
  textColored = function(s) uiCalls = uiCalls + 1 texts[#texts + 1] = tostring(s) end,
}, { __index = function() return stub end })
_G.io = { save = function(path, text)
  _G.__paths = _G.__paths or {}
  _G.__paths[#_G.__paths + 1] = tostring(path)
  if tostring(path):find('line_') then _G.__savedLine = text end
  if tostring(path):find('learn_') then _G.__learnText = text end
  if tostring(path):find('carline.log') then _G.__carlineLog = text end
  if tostring(path):find('probe.log') then _G.__probeLog = text end
  if tostring(path):find('wetedge_') then _G.__edgeLog = text end
  return true end, load = function(path)
    if PROTECTED and tostring(path):find('ui_car.json', 1, true) then
      return '{ "name": "Smoke GT3", "class": "race", "year": 2023, "tags": ["GT3"], "specs": { "bhp": "550 bhp", "weight": "1,300kg", "topspeed": "280+km/h" } }'
    end
    if rawget(_G, '__serveLearn') and tostring(path):find('learn_') then return _G.__learnText end
    return nil end, open = function() return nil end }
_G.script = {}
_G.__dirname = '.'
_G.__carlineBudget = 1e9    -- optimizer runs to the end in one frame
local modules = {}
-- CSP's surface raycast, for the surface probe (CARLINE_PROBE=1): asphalt everywhere
local fakeSurfaces = { raycastDetailed = function()
  return { surface = { key = 'ASPH-SMOKE', grip = 0.97, dirtAdditive = 0, isValid = true }, distance = 1 } end }
_G.require = function(name)
  if name == 'shared/sim/surfaces' then return fakeSurfaces end
  modules[name] = modules[name] or dofile(__appDir .. '/' .. name .. '.lua')
  return modules[name]
end
-- the slow fastest-line pass is measured by 'bench'; here it is skipped unless CARLINE_FULL=1
if not (os.getenv and os.getenv('CARLINE_FULL') == '1') then require('lineopt').STEPS = {} end

-- virtual time: the app reads os.clock (throttles, "every 10 s" saves, learning messages) and os.date, so the same
-- run gave different output depending on how fast the machine was. Here the clock only moves when frame() says so
-- (dt per frame) and the date is fixed: the output of two runs of the same code is identical (tools/golden.bat).
local realClock = os.clock
local vclock = 1000
os.clock = function() return vclock end
do
  local realDate = os.date
  os.date = function(fmt, t) return realDate('!' .. tostring(fmt or '%c'):gsub('^!', ''), t or 1762380000) end
end

-- strict globals (safety net for moving code between modules): from here on, reading or writing a global that is
-- not declared is an error. The app only declares what manifest.ini asks for (the window and draw callbacks);
-- anything else that leaks (a name left behind when moving code, a typo) stops the run with the name and the line.
-- The __ names are the smoke test's own optional outputs.
do
  local writable = { worker = true, windowMain = true, windowHud = true, draw3D = true }
  local optional = { __carlineNoWorker = true, __serveLearn = true, __learnText = true, __savedLine = true, __probeLog = true, __edgeLog = true, __carlineLog = true, __paths = true }
  setmetatable(_G, {
    __index = function(_, k)
      if optional[k] then return nil end
      error('strict globals: read of undeclared global "' .. tostring(k) .. '"', 2)
    end,
    __newindex = function(t, k, val)
      if not (writable[k] or optional[k]) then error('strict globals: write of undeclared global "' .. tostring(k) .. '"', 2) end
      rawset(t, k, val)
    end,
  })
  -- the net must really be there (a bare name, not only _G.name), or a green run would mean nothing
  if pcall(load('return __strict_selftest_read')) or pcall(load('__strict_selftest_write = 1')) then
    error('strict globals are not enforced by this interpreter')
  end
end

dofile(__appDir .. '/CarLine.lua')
if os.getenv and os.getenv('CARLINE_PROBE') == '1' then storage.probe = true end
-- CARLINE_EDGE=1 turns on the wet edge test (use it with CARLINE_WET=<water>); the fake tyres slip more near the edge
if os.getenv and os.getenv('CARLINE_EDGE') == '1' then
  storage.edgeLog = true
  car.lapCount = 0
  car.wheels = setmetatable({}, { __index = function()
    return { ndSlip = 0.6 + math.abs((car.position.z or 0)) * 0.02 } end })
end
if os.getenv and os.getenv('CARLINE_MARKS') then storage.markCount = tonumber(os.getenv('CARLINE_MARKS')) or 1 end
if BANK ~= 0 then storage.style, storage.lineW, storage.waveH = 3, 3.0, 0 end   -- a wide flat strip (Line style)

-- drive: speed follows 97% of whatever the line allows, so it brakes and accelerates like a driver would
local dt = 0.1
local maxMarks = 0
local function frame()
  vclock = vclock + dt
  script.update(dt)
  if workerStep then workerStep() end
  circles = 0
  draw3D()
  maxMarks = math.max(maxMarks, circles)
end

frame()   -- builds the track and the model
if not windowMain then error('windowMain missing') end
-- first run: the HUD points at the settings window until that one has been opened
texts = {}
windowHud(dt)
local hinted = false
for _, s in ipairs(texts) do if s:find('Settings:') then hinted = true end end
if not hinted then error('HUD: no hint about the settings window on the first run') end
windowMain(dt)
texts = {}
windowHud(dt)
for _, s in ipairs(texts) do if s:find('Settings:') then error('HUD: the settings hint stays after the main window was opened') end end

local vMin, vMax, brakeCalls, laps, last = 1e9, 0, 0, 0, 0
local v = 30
-- CARLINE_LIFT=1: the driver comes off the throttle at the same stretch of the first straight on every lap, where the
-- model has the car at full throttle: after two laps it must become a corner. CARLINE_CRASH=1: from the second lap on,
-- the car hits the wall inside the hairpin: that pass must count as a crash.
local LIFT = os.getenv and os.getenv('CARLINE_LIFT') == '1'
local CRASHED = false
local CRASH = os.getenv and os.getenv('CARLINE_CRASH') == '1'
bankCapture = BANK ~= 0
for f = 1, 1500 do
  -- speed the line would allow just ahead
  car.splinePosition = (car.splinePosition + v * dt / TRACK_LEN) % 1
  if car.splinePosition < last then laps = laps + 1 if car.lapCount then car.lapCount = car.lapCount + 1 end end
  last = car.splinePosition
  car.position = pointAt(car.splinePosition)
  car.speedKmh = v * 3.6
  local sTrack = car.splinePosition * TRACK_LEN
  if LIFT then
    local lifting = sTrack > 300 and sTrack < 420
    car.gas, car.brake = lifting and 0.4 or 1, 0
    if lifting then v = v - 1.5 * 9.81 * dt end
  end
  if CRASH and laps >= 1 then
    local hit = sTrack > 700 and sTrack < 712
    if hit and not CRASHED then v = v - 9 end                 -- the wall takes 9 m/s at once
    CRASHED = hit
    car.velocity = vec3(v, 0, 0)
    local kerb = laps == 1 and sTrack > 100 and sTrack < 112  -- a kerb touches the floor and takes nothing
    car.collidedWith, car.collisionDepth = (hit or kerb) and 0 or -1, (hit or kerb) and 0.3 or 0
  end
  bankCapture = BANK ~= 0 and f % 50 == 0      -- a sample of the frames is plenty
  frame()
  if f % 300 == 0 then windowMain(dt); windowHud(dt) end
  if f == 900 and os.getenv and os.getenv('CARLINE_WET_LATER') then sim.rainWater = tonumber(os.getenv('CARLINE_WET_LATER')) or 0 end   -- the water level changes mid-run
  if f == 750 then car.compoundIndex = 1 end   -- tyre change mid-run
  vMin, vMax = math.min(vMin, v), math.max(vMax, v)
  -- crude driver: accelerate 0.6 g, brake 1.2 g when the HUD says brake
  v = v + 0.6 * 9.81 * dt
  -- stay under the real corner limit of the fake track
  local s = car.splinePosition * TRACK_LEN
  local d, rr = s, nil
  for _, seg in ipairs(SEG) do
    if d < seg.len then rr = seg.r break end
    d = d - seg.len
  end
  if rr then
    -- the protected car is driven harder than it starts: its grip has to be learned
    local vmax = math.sqrt(rr * (PROTECTED and 1.8 or 1.4) * 9.81)
    if v > vmax then v = vmax end
    car.acceleration = vec3(v * v / rr / 9.81, 0, 0)
    if PROTECTED and laps == 1 and f % 40 == 0 then car.acceleration = vec3(6, 0, 0) end      -- a kerb now and then
  else
    car.acceleration = vec3(0, 0, 0)
  end
  if v > 80 then v = 80 end
end
bankCapture = false

if PROTECTED then
  local log = tostring(__carlineLog)
  if not log:find('starts as "gt3", corners 1.41 g', 1, true) then error('protected car: not started as a GT3') end
  -- the fake driver holds up to 1.8 g (1.86 g at full grip): learned from there, and never past it because of the kerbs
  local St = require('cl_state')
  local lat, vt = St.model.lat(25) / 9.81, St.model.vTop * 3.6
  print(string.format('    protected car: %.2f g at 90 km/h, top speed %.0f km/h', lat, vt))
  if lat < 1.5 or lat > 1.95 then error('protected car: grip out of range') end
  if math.abs(vt - 280) > 10 then error('protected car: top speed out of range') end
end

if AERO then
  local St2 = require('cl_state')
  local i, log = St2.model.info, tostring(__carlineLog)
  local want = ({ good = 'used: file', bad = 'used: game', wrong = 'tyre load, if' })[AERO]
  if not log:find(want, 1, true) then error('aero: not in the log: ' .. want) end
  local cla = i.claF + i.claR
  print(string.format('    aero %s: ClA %.2f, CdA %.2f, top speed %.0f km/h', AERO, cla, i.cda, St2.model.vTop * 3.6))
  if AERO == 'bad' and (math.abs(cla - 2.8) > 0.01 or math.abs(i.cda - 1.0) > 0.01) then error('aero: the game values were not used') end
  if AERO == 'good' and (cla > 1 or i.aeroLive) then error('aero: the file was not used') end
  if AERO == 'wrong' and math.abs(cla - 2.8 * 0.85) > 0.05 then error('aero: the load on the tyres was not used') end
end

if WORKER then
  local log = tostring(__carlineLog)
  local want = WORKER == 'dead' and 'speed profile worker: no answer, using the main thread' or 'speed profile computed on another CPU core'
  if not log:find(want, 1, true) then error('worker: not in the log: ' .. want) end
end

-- Grip learning: something the car did once teaches nothing, doing it again does (and only as much as the second time)
if not PROTECTED then
  local St2 = require('cl_state')
  local v0, acc0, brake0 = St2.v, car.acceleration, car.brake
  local seen, b = St2.CAL.latB, 5
  St2.v, car.brake = 55 / 3.6, 0
  local function hold(x)
    for i = 1, 60 do
      vclock = vclock + 0.05
      car.acceleration = vec3(i > 20 and x * St2.model.lat(St2.v) / 9.81 or 0, 0, 0)
      St2.hooks.trackCalibration(car, 0.05)
    end
    vclock = vclock + 20
    St2.hooks.applyCalibration()
  end
  local was, water0 = seen[b], St2.modelInputs.water
  -- never in the rain: it is saved per car, for the dry road too
  St2.modelInputs.water = 0.5
  hold(1.2)
  hold(1.2)
  if seen[b] ~= was then error('grip learning: grip seen in the rain was learned for the dry road') end
  St2.modelInputs.water = 0
  hold(1.25)
  if seen[b] ~= was then error('grip learning: a single reading was believed') end
  hold(1.15)
  -- on the banked track the car stands where the road helps it: that part is not grip
  local good = seen[b] and (BANK ~= 0 and seen[b] > 1 and seen[b] < 1.13 or BANK == 0 and math.abs(seen[b] - 1.15) < 0.02)
  if not good then error('grip learning: a repeated reading gave ' .. tostring(seen[b])) end
  seen[b], St2.modelInputs.water = was, water0
  St2.v, car.acceleration, car.brake = v0, acc0, brake0
end

-- A car whose downforce was not understood: what it does over 1.3 times the model is learned too, from two braking zones
if not PROTECTED and not AERO then
  local St2 = require('cl_state')
  local info, cal = St2.model.info, St2.CAL
  local v0, brake0, a0, bad0, ci0, seen0 = St2.v, car.brake, St2.accSmooth, info.aeroBad, St2.ci, cal.brakeB
  local function real(v) return math.min(5.5 * 9.81, St2.model.brake(v) * (1.1 + 0.00025 * v * v)) end     -- 2.4 times it at 260 km/h, up to the 5.5 g of an F1
  local function zones()
    cal.brakeB = {}
    for _ = 1, 2 do
      local v, a, t = 75, 0, 0
      car.brake, car.acceleration = 1, vec3(0, 0, 0)
      while v > 20 do
        local now = real(v) * math.min(1, t / 0.1)
        a = a + (now - a) * 0.15
        St2.v, St2.accSmooth = v, -a
        vclock = vclock + 1 / 60
        St2.hooks.trackCalibration(car, 1 / 60)
        v, t = v - now / 60, t + 1 / 60
      end
      car.brake = 0
      St2.hooks.trackCalibration(car, 1)
      vclock = vclock + 20
      St2.hooks.applyCalibration()
    end
  end
  info.aeroBad = true
  local water0, kv0 = St2.modelInputs.water, St2.pal.KV
  St2.modelInputs.water, St2.pal.KV = 0, {}        -- a dry, flat road
  zones()
  local out = {}
  for _, kmh in ipairs({ 100, 150, 200, 250, 280 }) do
    local v = kmh / 3.6
    local got = St2.pal.calRatio(cal.brakeB, v) * St2.model.brake(v) / real(v)
    out[#out + 1] = string.format('%d: %.2f', kmh, got)
    if got > 1.04 then error(string.format('braking: learned %.2f of the real one at %d km/h', got, kmh)) end
    if got < (kmh <= 200 and 0.93 or 0.75) then error(string.format('braking: only %.2f of the real one at %d km/h after two zones', got, kmh)) end
  end
  St2.modelInputs.water, St2.pal.KV = water0, kv0
  print('    car with unknown downforce, braking learned after two zones (share of the real one): ' .. table.concat(out, ', '))
  St2.v, car.brake, St2.accSmooth, info.aeroBad, St2.ci, cal.brakeB = v0, brake0, a0, bad0, ci0, seen0
end

-- Your own line: one like the line it replaces is kept, one with an S in it is not used
do
  local St2 = require('cl_state')
  local c
  for _, x in ipairs(St2.CORN) do if not c and St2.hooks.gripLimited(x) then c = x end end
  local own, start, use = c.own, c.ownStart, c.useOwn
  local function try(f)
    c.own, c.ownStart, c.useOwn = {}, -20, true
    for t = 1, 41 do c.own[t] = f(t) end
    St2.hooks.applyLines()
    return c.useOwn
  end
  if not try(function() return 0.02 end) then error('own line: a good one was rejected') end
  if try(function(t) return t > 20 and 1.5 or -0.7 end) then error('own line: one with an S was used') end
  c.own, c.ownStart, c.useOwn = own, start, use
  St2.hooks.applyLines()
end

-- One braking zone per turn: two slow points with no room to accelerate between them are held at the faster one's
-- speed; with room, both zones stay. The speeds to show are never over the profile's.
do
  local prof = require('profile')
  local n = 600
  local q = { N = n, top = 90, lat = {}, acc = {}, sn = {}, bank = {}, kv = {} }
  for k = 0, 90 do q.lat[k], q.acc[k] = 15, 5 end
  local function zones(gapPts)
    local vp, kk, dd, out = {}, {}, {}, {}
    for i = 1, n do
      local a, b = math.abs(i - 200), math.abs(i - 200 - gapPts)
      vp[i], kk[i], dd[i] = math.min(80, math.sqrt(40 ^ 2 + 40 * a), math.sqrt(38 ^ 2 + 40 * b)), 0, 2
      q.sn[i], q.bank[i], q.kv[i] = 0, 0, 0
    end
    prof.single(out, vp, kk, dd, q, 1)
    local lows, down = 0, true
    for i = 2, n do
      if out[i] > vp[i] + 1e-6 then error('single: faster than the profile') end
      if out[i] < out[i - 1] - 1e-4 then down = true
      elseif out[i] > out[i - 1] + 1e-4 then if down then lows = lows + 1 end down = false end
    end
    return lows
  end
  if zones(12) ~= 1 then error('single: a turn with a bump still has ' .. zones(12) .. ' braking zones') end
  if zones(95) ~= 2 then error('single: two separate turns have ' .. zones(95) .. ' braking zones') end
end

-- The step across the start/finish line is evened out, whether it was short, long or overlapping
for _, last in ipairs({ -1.5, 0.4, 3.6, 14, 40, -20 }) do
  local n, R = 400, 200
  if math.abs(last) > 6 then n, R = 2000, 1000 end
  local x, y, z = {}, {}, {}
  local total = 2 * math.pi * R
  for i = 1, n do
    local a = (i - 1) * (total - last) / (n - 1) / R
    x[i], y[i], z[i] = R * math.cos(a), 0, R * math.sin(a)
  end
  local seam = require('lineopt').evenSeam(x, y, z, n)
  if not seam then error('seam: not evened out for ' .. last) end
  -- the car's progress leads to the point it is next to
  local St2 = require('cl_state')
  local keepN, keepS = St2.N, St2.pal.seam
  St2.N, St2.pal.seam = n, seam
  for _, q in ipairs({ 5, 60, 200, n - 200, n - 60, n - 30 }) do
    local a = (q - 1) * (total - last) / (n - 1) / R          -- where the game puts progress (q - 1) / n
    local p = St2.pal.pointAt((q - 1) / n)
    local i = (math.floor(p + 0.5) - 1) % n + 1
    local d = math.sqrt((x[i] - R * math.cos(a)) ^ 2 + (z[i] - R * math.sin(a)) ^ 2)
    if d > 1.7 then error(string.format('seam: progress of point %d leads %.1f m away (last %.1f)', q, d, last)) end
  end
  St2.N, St2.pal.seam = keepN, keepS
  for i = 1, n do
    local j = i % n + 1
    local d = math.sqrt((x[j] - x[i]) ^ 2 + (z[j] - z[i]) ^ 2)
    if math.abs(d - total / n) > 0.15 then error(string.format('seam: a step of %.2f m at %d (last %.1f)', d, i, last)) end
    if math.abs(math.sqrt(x[i] ^ 2 + z[i] ^ 2) - R) > 0.05 + last * last / (8 * R) then error('seam: point off the track line') end
  end
end

-- Braking later than the line teaches it by how much; a few km/h over it near the apex, or a corner taken slowly, don't
do
  local St2 = require('cl_state')
  local f = St2.hooks.brakeFactor
  local N, VP, keep = St2.N, St2.VP, {}
  local c = { m = 300, zsOff = 60 }
  local t0 = 30
  for k = -60, 0 do keep[k] = VP[300 + k] VP[300 + k] = math.sqrt(t0 ^ 2 + 2 * 10 * 2 * -k) end
  local function pass(minV, dec, from)
    local v = {}
    for k = -60, -1 do if k >= -from then v[k] = math.sqrt(minV ^ 2 + 2 * dec * 2 * -k) end end
    return { minV = minV, vrec = v }
  end
  local q = f(c, pass(30, 12, 50), t0)
  if math.abs(q - 1.2) > 0.01 then error('braking: 20% harder read as x' .. q) end
  if f(c, pass(25, 16, 50), t0) ~= 1 then error('braking: learned from a corner taken slowly') end
  if f(c, pass(30, 14, 6), t0) ~= 1 then error('braking: learned from the last metres before the apex') end
  for k = -60, 0 do VP[300 + k] = keep[k] end

  -- and down: a car that brakes less than the line asks (Road America's T5, issue 4) ends with the marker where it really
  -- brakes, from passes that go straight on at first; missing the corner never teaches more braking
  local L, c1 = St2.hooks.LRN, nil
  for _, x in ipairs(St2.CORN) do
    if not c1 and x.zsOff >= 25 and L.missed(x, { minV = 1, minK = 9, rec = {} }, 30, 5) then c1 = x end
  end
  local b0, soft, early, pend = c1.bmult, c1.softR, c1.early, c1.pend
  local vt = 15
  local function drive(share, over)      -- share: what the car brakes, of the model. over: how far past the apex it stops slowing
    local p = { minV = vt, minK = over, rec = {}, vrec = {}, hard = {}, brakeK = -c1.zsOff }
    local v = vt
    for k = over, -c1.zsOff, -1 do
      p.vrec[k], p.hard[k] = v, true
      local sn = St2.pal.SN[(c1.m + k - 1) % St2.N + 1] or 0
      local v1 = v
      for _ = 1, 4 do v1 = math.sqrt(v * v + 2 * (share * (L.asked(c1, k, v) + L.asked(c1, k - 1, v1)) / 2 + 9.81 * sn) * 2) end
      v = v1
    end
    for k = -5, 10 do p.rec[k] = 0 end
    return p
  end
  c1.bmult, c1.softR, c1.early, c1.pend = 2, nil, nil, nil
  local missed = drive(0.9, 8)
  local a, b, d = St2.P[(c1.m - 9) % St2.N + 1], St2.P[c1.m], St2.P[(c1.m + 7) % St2.N + 1]
  for k = -2, 6 do missed.rec[k] = 5 end
  local one = L.missed(c1, missed, vt, 5)
  for k = -2, 6 do missed.rec[k] = -5 end
  if one == L.missed(c1, missed, vt, 5) then error('missed corner: outside and inside of the line are the same') end
  if L.missed(c1, drive(0.9, 8), vt, 5) then error('missed corner: a car on the line') end
  for k = -2, 6 do missed.rec[k] = one and 5 or -5 end
  if L.provisional(c1, missed) then error('missed corner: it taught something') end
  L.brakeDown(c1, missed, vt, true)
  if c1.bmult > 1.3 then error('missed corner: braking still x' .. c1.bmult) end
  for _ = 1, 6 do L.brakeDown(c1, drive(0.9, 0), vt, false) end
  local want = 0.9
  if math.abs(c1.bmult / want - 1) > 0.05 then error(string.format('braking down: x%.3f, the car does x%.3f', c1.bmult, want)) end
  c1.bmult, c1.softR = 1, nil
  L.brakeDown(c1, drive(0.6, 0), vt, false)
  if c1.bmult ~= 1 then error('braking down: learned from one pass') end
  local lazy = drive(0.6, 0)
  lazy.hard = {}
  for _ = 1, 4 do L.brakeDown(c1, lazy, vt, false) end
  if c1.bmult ~= 1 then error('braking down: learned from soft braking') end
  c1.bmult, c1.softR, c1.early, c1.pend = b0, soft, early, pend
  print('    braking learned down: from x2 to the real one after going straight on once')

  -- the audit of 0.8.1-test12: what a pass may teach, and what must survive a line made again
  local pal, hk = St2.pal, St2.hooks
  local keepText = hk.serialize()
  hk.applyGM()
  hk.computeProfile()        -- the line of the car model as it is now
  local m1, v0 = c1.mult, St2.VT[c1.m]
  -- a corner speed learned too high comes down in two passes with the tyres at their limit, never from one or from a slow lap
  local function slow(lim)
    local p = { minV = v0 * 0.9, minK = 0, vrec = {}, lim = {}, rec = {} }
    for k = -5, 5 do p.vrec[k], p.lim[k] = v0 * 0.9, lim end
    return p
  end
  c1.slowV = nil
  if L.cornerDown(c1, slow(true), v0) then error('corner speed down: learned from one pass') end
  if not L.cornerDown(c1, slow(true), v0) or c1.mult >= m1 * 0.97 then error('corner speed down: still x' .. c1.mult) end
  c1.mult, c1.slowV = m1, nil
  for _ = 1, 3 do if L.cornerDown(c1, slow(false), v0) then error('corner speed down: learned from a slow lap') end end
  -- driving at the limit does not learn the safety margin away
  c1.shown.sf = 0.9
  local withMargin = pal.need(c1, v0)
  c1.shown.sf = 1
  if math.abs(withMargin / pal.need(c1, v0) - 0.9) > 1e-6 then error('the margin is learned away') end

  local car = { splinePosition = 0, speedKmh = 200, position = vec3(0, 0, 0), wheelsOutside = 0, collidedWith = -1, gas = 1, brake = 0 }
  local ci, v, solo = St2.ci, St2.v, storage.soloOnly
  storage.soloOnly = false      -- another car on track in CARLINE_CARS
  local function at(k, speed)
    St2.ci, St2.v = (c1.m + k - 1) % St2.N + 1, speed
    car.position = St2.P[St2.ci]
    hk.trackLearning(car)
  end
  -- a pass that starts past the apex (out of the pits, a new line) teaches nothing
  St2.pass, c1.pend, c1.cool, c1.tLen = nil, nil, nil, nil
  at(2, v0 * 1.4)
  if St2.pass and St2.pass.c == c1 and St2.pass.valid then error('a pass from after the apex counts') end
  St2.pass = nil
  -- an off after the apex and then back to the pits: nothing learned stays, and the off counts
  local other = (c1.m + math.floor(St2.N / 2)) % St2.N
  c1.pend, c1.cool, c1.bmult = nil, nil, 1
  for k = -c1.zsOff, 1 do at(k, math.max(12, v0 * 1.2)) end
  if not c1.pend or c1.mult <= m1 then error(string.format('faster pass: not learned at the apex: x%.3f, it was x%.3f, valid %s, line %.1f shown %.1f gm %.3f, need %.3f', c1.mult, m1, tostring(St2.pass and St2.pass.valid), v0, c1.shown.v, c1.shown.gm, pal.need(c1, v0 * 1.2))) end
  car.wheelsOutside = 4
  at(2, math.max(12, v0 * 1.2))
  car.wheelsOutside = 0
  St2.ci = other + 1
  hk.trackLearning(car)
  if c1.pend or c1.mult >= m1 or (c1.cool or 0) < 1 then error('off and back to the pits: what the pass taught stayed, x' .. c1.mult) end
  St2.pass, pal.watch = nil, nil
  St2.ci, St2.v, storage.soloOnly = ci, v, solo

  -- learning file: corners that moved 10 m keep their learning, one without a corner on this line stays in the file
  local n, moved = 0, {}
  for l in keepText:gmatch('[^\n]+') do
    local a, rest = l:match('^(%d+);[%d%.]+(;.*)$')
    if a then
      n = n + 1
      l = string.format('%d;1.2%02d00%s', (tonumber(a) + 5 - 1) % St2.N + 1, n % 100, rest)
    end
    moved[#moved + 1] = l
  end
  local far = nil
  for i = 1, St2.N, 5 do
    local ok = true
    for _, x in ipairs(St2.CORN) do if math.abs((x.m - i + St2.N / 2) % St2.N - St2.N / 2) < 40 then ok = false end end
    if ok then far = i break end
  end
  if far then moved[#moved + 1] = far .. ';1.33300;5;5;30.000;5.0000;5.0000;1;5.0000;0.0000;0.0000;0;0;1.0000;9;0' end
  local files, load0, save0 = {}, io.load, io.save
  local name = 'learn_'
  io.load = function(p) if tostring(p):find(name, 1, true) then return table.concat(moved, '\n') end return load0(p) end
  io.save = function(p, t) if tostring(p):find(name, 1, true) then files[1] = t return true end return save0(p, t) end
  hk.loadLearning()
  local bad = 0
  for _, x in ipairs(St2.CORN) do if not x.lift and x.mult < 1.2 then bad = bad + 1 end end
  hk.saveLearning()
  io.load, io.save = load0, save0
  if bad > 0 then error(bad .. ' corners lost their learning when the line moved 10 m') end
  if far and not (files[1] or ''):find('\n' .. far .. ';1.33300', 1, true) then error('a learned corner missing on this line was erased from the file') end
  moved = { keepText }
  io.load = function(p) if tostring(p):find(name, 1, true) then return keepText end return load0(p) end
  hk.loadLearning()
  io.load = load0
  hk.saveLearning()
  print('    learning: survives a moved line, comes down at the limit, not from pits exits or after an off')
end

-- Your own line is taken after two clearly faster passes in a real corner, never with the line locked nor where the car
-- is flat out; making the line again drops it and keeps the speeds learned
do
  local St2 = require('cl_state')
  local c
  for _, x in ipairs(St2.CORN) do if not c and St2.hooks.gripLimited(x) then c = x end end
  local keep = { c.own, c.ownStart, c.useOwn, c.aiBestT, c.ownT, c.ownSeen }
  local function pass(gain, g, v)
    St2.hooks.judgeLine(c, { maxDev = 0, t = 1e6, rec = {}, latG = 1, minV = 20 })       -- fills in c.aiVirtT
    c.aiBestT = c.aiVirtT
    St2.hooks.judgeLine(c, { maxDev = 2, t = c.aiVirtT * (1 - gain), latG = g or 0.95, minV = v or 21, rec = setmetatable({}, { __index = function() return 0.02 end }) })
    return c.useOwn
  end
  local function clear() c.own, c.useOwn, c.ownT, c.ownSeen = nil, false, 0, nil end
  clear()
  if pass(0.005) or pass(0.005) or c.ownSeen then error('own line: taken for a tiny gain') end
  if pass(0.03) then error('own line: taken after one pass') end
  if not pass(0.03) then error('own line: not taken after two faster passes') end
  clear()
  if pass(0.03, 1) or pass(0.03, 1) then error('own line: taken with no less sideways force') end
  if pass(0.03, 0.9, 18) or pass(0.03, 0.9, 18) then error('own line: taken from a slower corner') end
  clear()
  storage.lockLine = true
  if pass(0.03) or pass(0.03) then error('own line: taken with the line locked') end
  storage.lockLine = false
  local flat = St2.VPA[c.m]
  St2.VPA[c.m] = 1
  if pass(0.03) or pass(0.03) then error('own line: taken where the car is flat out') end
  St2.VPA[c.m] = flat
  pass(0.03)
  if not pass(0.03) then error('own line: not taken (2)') end
  local m0, mult = c.m, c.mult
  __serveLearn = true
  St2.hooks.startOptimizer(true)
  for _ = 1, 30 do frame() end
  __serveLearn = nil
  for _, d in ipairs(St2.CORN) do
    if d.useOwn or d.own then error('own line: still there after making the line again') end
    if d.m == m0 and d.mult < mult - 0.001 then error('recompute: the learned speed was lost') end
  end
end

-- Smoothing slider: once it is still, the line is tuned again with the new value and saved with it
do
  storage.smooth = 0.8
  for _ = 1, 30 do frame() end
  local head = tostring(__savedLine):match('^[^\n]*')
  if not head:find(';s80', 1, true) then error('smoothing: the line was not tuned again (' .. head .. ')') end
end
-- Replay: no line drawn, and nothing learned from the car it moves
do
  local quads, realQuad = 0, render.quad
  render.quad = function(...) quads = quads + 1 return realQuad(...) end
  frame()
  if quads == 0 then error('replay: the line was not being drawn before it') end
  sim.isReplayActive = true
  local before, saved = __paths and #__paths or 0, 0
  quads = 0
  for _ = 1, 200 do
    car.splinePosition = (car.splinePosition + 70 * dt / TRACK_LEN) % 1
    car.position, car.speedKmh = pointAt(car.splinePosition), 250
    frame()
  end
  for i = before + 1, #(__paths or {}) do if __paths[i]:find('learn_') or __paths[i]:find('calib_') then saved = saved + 1 end end
  if quads > 0 or circles > 0 then error('replay: the line is drawn') end
  if saved > 0 then error('replay: something was learned from it') end
  sim.isReplayActive = false
  frame()
  render.quad = realQuad
end
-- CARLINE_PERF=1: microbenchmark of update and draw3D (the cost of the code, not of the fake car). 1500 frames
-- each, 3 rounds, the best round; compare with the number from before a change (tools/golden.bat perf).
if os.getenv and os.getenv('CARLINE_PERF') == '1' then
  local function timeIt(name, fn)
    local best = math.huge
    for _ = 1, 3 do
      local t0 = realClock()
      for _ = 1, 1500 do
        car.splinePosition = (car.splinePosition + 30 * dt / TRACK_LEN) % 1
        car.position = pointAt(car.splinePosition)
        car.speedKmh = 30 * 3.6
        vclock = vclock + dt
        fn()
      end
      best = math.min(best, realClock() - t0)
    end
    print(string.format('PERF %s %.4f ms/frame', name, best / 1500 * 1000))
  end
  car.acceleration = vec3(0, 0, 0)
  timeIt('update', function() script.update(dt) end)
  timeIt('draw3D', draw3D)
end

-- every style, standing up and flat, and its settings panel
for style = 1, 4 do
  storage.style = style
  draw3D()
  windowMain(dt)
end
storage.style = 4

-- the text of the main window (the mocked tab bar draws every tab) and of the HUD: how many lines and a checksum,
-- so a window that changes without anyone noticing shows up in the golden photo
local function textHash(list)
  local h = 0
  for _, line in ipairs(list) do
    for i = 1, #line do h = (h * 31 + line:byte(i)) % 1000000007 end
    h = (h * 31 + 10) % 1000000007
  end
  return h
end
texts = {}
windowMain(dt)
print(string.format('    window: %d lines, text hash %d', #texts, textHash(texts)))
texts = {}
windowHud(dt)
print(string.format('    HUD: %d lines, text hash %d', #texts, textHash(texts)))

-- one brake marker at a time by default, however many corners are in view
if maxMarks > storage.markCount then error('brake markers drawn at once: ' .. maxMarks .. ' (setting ' .. storage.markCount .. ')') end
print(string.format('OK  %s: %d laps, speed %.0f-%.0f km/h, ui lines drawn %d, most brake markers at once %d', carId, laps, vMin * 3.6, vMax * 3.6, uiCalls, maxMarks))

texts = {}
windowMain(dt)
for _, s in ipairs(texts) do
  if s:find('Tyres') or s:find('Friction') or s:find('Downforce') or s:find(' g ') or s:find('Top speed')
    or s:find('Learned') or s:find('AI expected') or s:find('Error') or s:find('not available') or s:find('^C%d') or s:find('Smooth line') or s:find('Tuned') or s:find('Tuning') or s:find('Not available') then
    print('    ' .. s)
  end
end

-- optimal line shape on the first hairpin: should go outside -> inside (apex) -> outside
if __savedLine then
  local n = {}
  for num in __savedLine:match('\n(.*)$'):gmatch('[^,]+') do n[#n + 1] = tonumber(num) end
  local N = #n
  local function at(m) return n[math.floor(m / TRACK_LEN * N) + 1] end
  local parts = {}
  for m = 0, 1000, 40 do parts[#parts + 1] = string.format('%d:%.1f', m, -at(m)) end
  print('    offsets toward +z (inside of every corner), every 40 m: ' .. table.concat(parts, ' '))
end

if __probeLog then
  print('    probe.log written: ' .. select(2, __probeLog:gsub('\n', '\n')) .. ' lines, a sample: ' .. (__probeLog:match('\n([^\n]+)') or ''):sub(1, 150))
end

if os.getenv and os.getenv('CARLINE_EDGE') == '1' then
  if not __edgeLog then error('wet edge test: no wetedge_*.log was written') end
  print('    wetedge log:')
  for l in __edgeLog:gmatch('[^\n]+') do print('      ' .. l:sub(1, 140)) end
end

-- clock times and durations change on every run: keep the text, drop the numbers, so the output can be diffed
local function norm(l)
  return (l:gsub('^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d ', ''):gsub(' in [%d%.]+ m?s', ' in <time>'))
end

-- the app logs its errors instead of crashing: show them, so a "passing" run can't hide one
if __carlineLog then
  for l in __carlineLog:gmatch('[^\n]+') do
    if l:find('%[error%]') or l:find('^    ') then print('LOG ' .. l) end
  end
  for l in __carlineLog:gmatch('[^\n]+') do
    if l:find('%[info%]') then print('    log: ' .. norm(l):sub(1, 160)) end
    if l:find('%[gear%]') then print('    log: ' .. norm(l):sub(1, 230)) end
  end
end

if LIFT and not (__carlineLog and __carlineLog:find('lift corner learned', 1, true)) then
  error('lift corners: the repeated lift on the straight never became a corner')
end
if CRASH and not tostring(__carlineLog):find('without losing speed: not a crash', 1, true) then error('crash: a kerb was taken for a crash') end
if CRASH and not (__carlineLog and __carlineLog:find('crash in the corner', 1, true)) then
  error('crash: a hit inside the corner was not counted (collidedWith / collisionDepth)')
end

-- the app swallows errors raised inside its protected calls, so the wet-road parts that fail silently are
-- checked by what they leave behind
local wet = tonumber(os.getenv and os.getenv('CARLINE_WET') or '0') or 0
if wet >= 0.3 then
  -- the fake car holds more lateral g than the wet model predicts without sliding: live grip must go up
  if not (__carlineLog and __carlineLog:find('grip bonus on a wet road', 1, true)) then
    error('wet road: the live grip never went up (PAL.trackSlip does not reach its non-sliding branch)')
  end
end
if os.getenv and os.getenv('CARLINE_WET_LATER') and tonumber(os.getenv('CARLINE_WET_LATER')) > 0 then
  -- the water level changed mid-run: the line for the new level must be built and saved under its own key
  -- (the key holds the distance from the edges, so a second level means a second line_*.txt)
  local seen, names = {}, {}
  for _, p in ipairs(__paths or {}) do
    local name = p:find('line_') and p:match('[^/\\]+$')
    if name and not seen[name] then seen[name] = true names[#names + 1] = name end
  end
  if #names < 2 then
    error('water level change: no line was saved for the new level (PAL.rewet failed); lines saved: ' .. table.concat(names, ', '))
  end
end

-- banking: on a tilted road the strip must lie on the road. Its two side corners are at the same distance along
-- the line, so their height difference has to be the road's between them. Only strips across a real tilt
-- count, and the slope is measured over a few metres, so it may be off by a third; a flat strip is off by all of it.
if BANK ~= 0 then
  local good, tilted = 0, 0
  for _, q in ipairs(bankQuads) do
    local expected = roadY(q[4]) - roadY(q[2])        -- height the road gains between the two corners
    if math.abs(expected) > 0.1 then
      tilted = tilted + 1
      if math.abs((q[3] - q[1]) - expected) < 0.35 * math.abs(expected) + 0.03 then good = good + 1 end
    end
  end
  print(string.format('    banking %.2f: %d strips drawn, %d across a tilt, %d%% of those lie on the road', BANK, #bankQuads, tilted,
    tilted > 0 and math.floor(100 * good / tilted) or 0))
  if tilted < 100 then error('banking test: too few strips across a tilt to mean anything') end
  if good < 0.95 * tilted then error('banking: the drawn line does not follow the banking of the road (PAL.gradX / SY)') end
end

-- night detection: the "night" figure of the Diagnostics hint, against what the run expects
local nightMin, nightMax = tonumber(os.getenv and os.getenv('CARLINE_NIGHT_MIN') or ''), tonumber(os.getenv and os.getenv('CARLINE_NIGHT_MAX') or '')
if nightMin or nightMax then
  texts = {}
  windowMain(dt)
  local shown
  for _, s in ipairs(texts) do shown = shown or s:match('night (%d+)%%') end
  if not shown then error('night test: the Diagnostics hint shows no night figure') end
  shown = tonumber(shown)
  print(string.format('    night %d%% (expected %s%s)', shown, nightMin and ('>= ' .. nightMin) or '', nightMax and ('<= ' .. nightMax) or ''))
  if nightMin and shown < nightMin then error('night test: ' .. shown .. '% is below ' .. nightMin) end
  if nightMax and shown > nightMax then error('night test: ' .. shown .. '% is above ' .. nightMax) end
end

-- learning: what is learned on a wet road is kept apart from the dry one (the dry values say nothing about rain)
do
  local dry, wetSaves = 0, 0
  for _, p in ipairs(__paths or {}) do
    if p:find('learn_') then
      if p:find('_wet') then wetSaves = wetSaves + 1 else dry = dry + 1 end
    end
  end
  local later = tonumber(os.getenv and os.getenv('CARLINE_WET_LATER') or '')
  if wet >= 0.3 and not later and dry > 0 then
    error('wet learning: ' .. dry .. ' learning saves went to the dry file on a wet road')
  end
  if wet >= 0.3 and not later and wetSaves == 0 then error('wet learning: nothing was saved to the wet file') end
  if wet < 0.125 and later and later >= 0.3 and (dry == 0 or wetSaves == 0) then
    error(string.format('wet learning: the water came mid-run, but the saves are %d dry and %d wet (both expected)', dry, wetSaves))
  end
end
