-- Benchmark of lineopt.lua: lap time vs computing time of each pass, on a fake track, with a real car model.
-- MoonSharp is much slower than CSP's LuaJIT, so compare the times between passes, not with the game.
-- Needs harness.lua loaded first (global parseIni, parseLut).

local carId = __benchCar
local CarModel = dofile(__appDir .. '/carmodel.lua')
local LineOpt = dofile(__appDir .. '/lineopt.lua')

local function readFile(name) return __readCarData(carId, name) end
local model = assert(CarModel.build({
  ini = function(name) return parseIni(readFile(name), readFile) end,
  lut = function(name) return parseLut(readFile(name)) end,
}, {}))

-- track, 12 m wide: straight with an S (r=60 left + right), 90-degree r=40 corner, long r=180 corner,
-- then the same again (point-symmetric, so it closes exactly)
local HALF = {
  { 250 }, { 60, math.pi / 3 }, { 60, -math.pi / 3 }, { 250 }, { 40, math.pi / 2 }, { 200 }, { 180, math.pi / 2 },
}
local SEG = {}
for _ = 1, 2 do for _, s in ipairs(HALF) do SEG[#SEG + 1] = s end end
local LEN = 0
for _, s in ipairs(SEG) do LEN = LEN + (s[2] and s[1] * math.abs(s[2]) or s[1]) end

local STEP = 2
local N = math.floor(LEN / STEP)
local px, pz, h, x, z = {}, {}, 0, 0, 0
local si, left = 1, nil
local function advance(d)
  while d > 0 do
    local s = SEG[si]
    local segLen = s[2] and s[1] * math.abs(s[2]) or s[1]
    left = left or segLen
    local l = math.min(d, left)
    if s[2] then
      local a = l / s[1] * (s[2] > 0 and 1 or -1)
      local r = s[1] * (s[2] > 0 and 1 or -1)
      x = x + r * (math.sin(h + a) - math.sin(h))
      z = z + r * (math.cos(h) - math.cos(h + a))
      h = h + a
    else
      x, z = x + l * math.cos(h), z + l * math.sin(h)
    end
    left, d = left - l, d - l
    if left <= 1e-9 then si, left = si % #SEG + 1, nil end
  end
end
for i = 1, N do
  px[i], pz[i] = x, z
  advance(LEN / N)
end
local sx, sz, lo, hi = {}, {}, {}, {}
local half = model.info.halfWidth + 0.2
for i = 1, N do
  local j = i % N + 1
  local dx, dz = px[j] - px[i], pz[j] - pz[i]
  local l = math.sqrt(dx * dx + dz * dz)
  sx[i], sz[i] = dz / l, -dx / l
  lo[i], hi[i] = -(6 - half), 6 - half
end
local lat, brk, acc = {}, {}, {}
local VCAP = 420 / 3.6
for i = 0, math.floor(VCAP) + 1 do
  lat[i + 1], brk[i + 1], acc[i + 1] = model.lat(i), model.brake(i), model.accel(i)
end
local inp = { N = N, step = STEP, px = px, pz = pz, sx = sx, sz = sz, lo = lo, hi = hi,
  lat = lat, brk = brk, acc = acc, tableStep = 1, vcap = VCAP }

local function fmt(t) return string.format('%d:%06.3f', math.floor(t / 60), t % 60) end
print(string.format('closure gap %.2f m', math.sqrt((px[N] + (px[2] - px[1]) - px[1]) ^ 2 + (pz[N] + (pz[2] - pz[1]) - pz[1]) ^ 2)))
print(string.format('%s on a %.0f m fake track, %d points', carId, LEN, N))

local t0 = os.clock()
local nS, lapAI, lapS = LineOpt.run(inp, 'smooth', nil, nil, { iters = __benchIters })
local tS = os.clock() - t0
print(string.format('  AI line            %s', fmt(lapAI)))
print(string.format('  smooth (%3d it)    %s  %+.3f s   %.0f ms', __benchIters or LineOpt.ITERS, fmt(lapS), lapS - lapAI, tS * 1000))

for _, pass in ipairs(__benchPasses or {}) do
  t0 = os.clock()
  local n2, _, lap2, nc = LineOpt.run(inp, 'refine', nS, nil, pass)
  local tR = os.clock() - t0
  print(string.format('  refine %-11s %s  %+.3f s   %.0f ms   (%d control points)', pass.name, fmt(lap2), lap2 - lapAI, tR * 1000, nc))
end
