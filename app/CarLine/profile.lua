-- Speed profile of a line: the highest speed at every point from its curvature, then the braking ramps computed backwards
-- and the acceleration forwards. Pure Lua (no CSP calls): the app runs it in the main thread when the car is stopped, and
-- profileworker.lua on another CPU core while driving, on memory both can see (M.layout).

local M = {}
local G = 9.81

-- Friction circle: the share of the tyres' braking or traction left free while they also hold the car in a turn.
-- Using a share r of the lateral grip leaves sqrt(1 - r^2) of the longitudinal one. Without it the profile asked for
-- full braking while the car was still turning near its limit (a left-right sequence: braking for the second corner
-- while still coming out of the first), and the car slid at the brake marker, ABS or not.
-- k: curvature at the point, v: speed, latMax: lateral grip available there (m/s^2, with the same margins as the corner).
function M.circle(k, v, latMax)
  if latMax <= 0 then return 0 end
  local r = k * v * v / latMax
  if r >= 1 then return 0 end
  return math.sqrt(1 - r * r)
end

-- Reads a table of the car's limits at 0, 1, 2 ... top m/s
function M.look(t, v, top)
  if v <= 0 then return t[0] end
  local i = math.floor(v)
  if i >= top then return t[top] end
  return t[i] + (t[i + 1] - t[i]) * (v - i)
end

-- vt, vp: results (corner speed, final speed). kk, dd: curvature of the line and metres to the next point.
-- q = { N, top, cap, lat, brk, acc (0..top), kv, sn, bank (1..N) }: car limits, road shape and banking (m/s^2)
-- sf, sb: corner and braking margins. gm, bm: learned grip and braking factors per point (or nil).
-- withAccel also limits how fast the car can accelerate out of corners. gs scales grip and braking.
-- breathe(i, every), if given, is called along the way.
function M.run(vt, vp, kk, dd, q, sf, sb, gm, bm, withAccel, gs, breathe)
  gs = gs or 1
  local N, top, cap = q.N, q.top, q.cap
  local LAT, BRK, ACC, KV, SN, bank = q.lat, q.brk, q.acc, q.kv, q.sn, q.bank
  local look, circle = M.look, M.circle
  local lat0, brk0 = LAT[0], BRK[0]
  local function gmAt(i) return (gm and gm[i] or 1) * gs end
  local function latAt(i, v)
    local m = sf * gmAt(i)
    return look(LAT, v, top) * m + lat0 * m / G * v * v * KV[i] + bank[i]
  end
  -- highest speed where the lateral grip covers the curvature
  local function cornerSpeed(k, mult, add)
    if look(LAT, cap, top) * mult + add >= k * cap * cap then return cap end
    local lo, hi = 0, cap
    for _ = 1, 22 do
      local mid = (lo + hi) * 0.5
      if look(LAT, mid, top) * mult + add >= k * mid * mid then lo = mid else hi = mid end
    end
    return lo
  end
  for i = 1, N do
    local m = sf * gmAt(i)
    local vmax = cornerSpeed(kk[i] - lat0 * m / G * KV[i], m, bank[i])
    vt[i] = vmax
    vp[i] = vmax
    if breathe then breathe(i, 80) end
  end
  for _ = 1, 2 do
    for i = N, 1, -1 do
      local nv = vp[i % N + 1]
      local tyre = sb * gs * (look(BRK, nv, top) + brk0 / G * nv * nv * KV[i]) * (bm and bm[i] or 1)
      local a = math.max(0.1, tyre * circle(kk[i], nv, latAt(i, nv)) + G * SN[i])
      local lim = math.sqrt(nv * nv + 2 * a * dd[i])
      if lim < vp[i] then vp[i] = lim end
      if breathe then breathe(i, 400) end
    end
  end
  if withAccel then
    for _ = 1, 2 do
      for i = 1, N do
        local pv = vp[i]
        local j = i % N + 1
        local a = look(ACC, pv, top) * circle(kk[i], pv, latAt(i, pv)) - G * SN[i]
        local lim = math.sqrt(math.max(0, pv * pv + 2 * a * dd[i]))
        if lim < vp[j] then vp[j] = lim end
        if breathe then breathe(i, 400) end
      end
    end
  end
end

-- The speeds to show. A turn can have two slow points with a slightly faster stretch between them (a bump in the
-- curvature, two corners that are nearly one): the line went red, let go for a moment and went red again, as two braking
-- zones in one turn. If a car leaving the first slow point at full throttle would gain less than M.HOLD over the faster of
-- the two before braking again, that stretch gets the faster one's speed: brake once and hold it. Two turns with room to
-- accelerate between them keep both braking zones. Only for showing: the learning uses vp as it is.
M.HOLD = 10 / 3.6     -- m/s
M.HOLD_M = 200        -- m between the two slow points, at most
function M.single(out, vp, kk, dd, q, sf, gm)
  local N, top = q.N, q.top
  for i = 1, N do out[i] = vp[i] end
  local held = 0
  for _ = 1, 6 do
    -- slow points: the last point of each stretch that ends going up and was reached going down
    local low, down = {}, false
    for pass = 1, 2 do                       -- the first lap only finds out how it arrives at the start
      for i = 1, N do
        local a, b = out[i], out[i % N + 1]
        if b < a - 1e-4 then down = true
        elseif b > a + 1e-4 then
          if down and pass == 2 then low[#low + 1] = i end
          down = false
        end
      end
    end
    local n, changed = #low, false
    if n < 2 then break end
    for x = 1, n do
      local a, b = low[x], low[x % n + 1]
      local hold = math.max(out[a], out[b])
      local v, peak, dist, j = out[a], 0, 0, a
      while j ~= b and dist <= M.HOLD_M do
        local lat = (M.look(q.lat, v, top) + q.lat[0] / G * v * v * q.kv[j]) * sf * (gm and gm[j] or 1) + q.bank[j]
        local acc = M.look(q.acc, v, top) * M.circle(kk[j], v, lat) - G * q.sn[j]
        v = math.sqrt(math.max(1, v * v + 2 * acc * dd[j]))
        dist = dist + dd[j]
        j = j % N + 1
        if v > out[j] then v = out[j] end
        if v > peak then peak = v end
      end
      if j == b and peak - hold < M.HOLD then
        j = a
        while j ~= b do
          if out[j] > hold then out[j] = hold changed = true end
          j = j % N + 1
        end
        held = held + 1
      end
    end
    if not changed then break end
  end
  return held
end

-- Memory shared by the app and the worker (ac.connect). The app fills the inputs and raises req; the worker computes,
-- fills vt..bp and sets ack to that req. alive is set by the worker when it starts. Arrays are used from index 1 (the
-- car's limits from 0).
function M.layout(N, top)
  local T = ac.StructItem
  local function pts() return T.array(T.float(), N + 1) end
  local function spd() return T.array(T.float(), top + 1) end
  return {
    T.key('CarLine.profile.' .. N .. '.' .. top),
    alive = T.int32(), req = T.int32(), ack = T.int32(), full = T.int32(),
    cap = T.float(), sf = T.float(), sb = T.float(),
    lat = spd(), brk = spd(), acc = spd(),
    k = pts(), d = pts(), ka = pts(), da = pts(), kv = pts(), sn = pts(), bank = pts(), gm = pts(), bm = pts(),
    vt = pts(), vp = pts(), at = pts(), ap = pts(), bt = pts(), bp = pts(),
  }
end

-- What the worker does for one request
function M.serve(m, N, top)
  local q = { N = N, top = top, cap = m.cap, lat = m.lat, brk = m.brk, acc = m.acc, kv = m.kv, sn = m.sn, bank = m.bank }
  M.run(m.vt, m.vp, m.k, m.d, q, m.sf, m.sb, m.gm, m.bm)
  M.run(m.at, m.ap, m.ka, m.da, q, 1, 1, m.gm, m.bm, true)
  if m.full ~= 0 then M.run(m.bt, m.bp, m.ka, m.da, q, m.sf, m.sb) end
end

return M
