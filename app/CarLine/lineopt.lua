-- Fastest line for a car, inside the track edges. Pure Lua (no CSP calls), so it can run in a CSP
-- background worker (lineworker.lua), in the main thread as a fallback, or in the offline tests.
--
-- input = {
--   N, step               points of the AI line and metres between them
--   px, pz, sx, sz        AI line points and their sideways direction (1..N)
--   lo, hi                allowed sideways offsets from the AI line (1..N)
--   lat, brk, acc         car limits in m/s^2 at speeds 0, tableStep, 2*tableStep... (1-based: [1] = 0 m/s)
--   tableStep, vcap
-- }
-- Two stages, so the app has a usable line right away and a better one later:
--   M.run(input, "smooth")             least-curvature line (fast, done when the track loads)
--                                      -> offsets (1..N), lap time of the AI line, lap time of the result
--   M.run(input, "refine", n, report)  fastest line for the car, starting from offsets n (slow, background)
--                                      -> offsets, lap time at the start, lap time of the result, control points
-- report(fraction, status) is called now and then (to show progress or to yield).
-- Optional o = { iters, steps, sweeps, tol, lmin } overrides M.ITERS, M.STEPS, M.SWEEPS, M.TOL and M.LMIN.

local M = {}

-- Control point spacing. A straight chord of length L across a curve of radius R strays L^2 / (8R) from it,
-- so the longest spacing that keeps the line within TOL of a smooth curve is L = sqrt(8 * TOL * R)
-- = sqrt(8 * TOL / curvature). Dense in corners, sparse on straights.
-- A handful of points per corner is enough. With one every 3-6 m the fastest-line stage had room to weave: fn_imola, 285
-- changes of curvature per lap (17 in the least-curvature line); with these values 35, for 0.26 s of lap time that was
-- mostly not real (see SMOOTH). input.tol and input.lmin override them (the app's Smoothing slider).
M.TOL = 0.2         -- m
M.LMIN = 15         -- m
M.LMAX = 80         -- m

M.LEVELS = { 16, 8, 4, 2, 1 }           -- smoothing: every 16th point, then every 8th... then all
M.LEVEL_ITERS = { 120, 80, 40, 20, 10 } -- passes at each level (coarse ones are cheap)
M.ITERS = 100                           -- o.iters scales LEVEL_ITERS (100 = as listed)
M.STEPS = { 0.8, 0.4, 0.2, 0.1 }   -- sideways nudges tried in the fastest-line stage (m)
M.SWEEPS = 2
-- A second, slower pass run in the background after the normal one (CarLine.lua: startRefine(line, true)): the same
-- control points, more and smaller nudges, more sweeps.
-- wide: before the sweeps of each step, nudges over this many times the track. Moving a whole corner exit out needs all of
-- it to move at once: any part of it alone makes the lap slower, and the line stayed where the smoothing left it (Fuji,
-- the hairpin of sector 2: 10 m of road unused on the way out, 0.1 to 0.2 s a lap).
M.HEAVY = { wide = { 4, 2 }, sweeps = 4, steps = { 1.6, 0.8, 0.4, 0.2, 0.1, 0.05 } }
M.POLISH = 4        -- [1 2 1]/4 smoothing passes after every sweep of the fastest-line stage (0 = off)
M.POLISH_TOL = 0.005 -- s: a smoothed line is kept unless it is slower than this (checked after every sweep)
M.POLISH_END_TOL = 0.02 -- s: the same, once more at the end
-- Cost of a wavy line, in seconds per 1/m^3: SMOOTH * integral of (change of curvature per metre)^2. The lap model
-- measures curvature over 16 m, so bends shorter than that looked free and the tuning used them to gain time that does
-- not exist (fn_imola, Variante Alta: the line swung every 8 m). input.smooth overrides it (the app's slider).
M.SMOOTH = 30
M.BACK = 400        -- m of track before a change whose speeds are recomputed (braking reaches back)
M.FWD = 900         -- m after it (acceleration reaches further)

-- Where the track's own line ends and starts again, the step between the last point and the first isn't the same as the
-- others (the game's progress runs over a different length). Everything here takes the points as evenly spaced, so
-- that step bent the line there. x, y, z (1..N) are spread evenly over M.SEAM points on each side (more when a lot is
-- missing or repeated, so no step is over 4% off); the rest stay.
-- Returns { from, u }: point from + k - 1 (going round past N) is now where the old numbering had u[k]; false if nothing
-- was done.
M.SEAM = 40
function M.evenSeam(x, y, z, N, W)
  W = W or M.SEAM
  if N < 6 * W then return false end
  local function at(k) return (k - 1) % N + 1 end
  local function gap(a, b) return math.sqrt((x[b] - x[a]) ^ 2 + (z[b] - z[a]) ^ 2) end
  local step = gap(N - 2 * W, N - W) / W
  local list = {}
  for k = N - W, N do list[#list + 1] = k end
  -- points of the end that already reached the start
  local ux, uz = x[3] - x[1], z[3] - z[1]
  local ul = math.max(1e-6, math.sqrt(ux * ux + uz * uz))
  while #list > 2 do
    local e = list[#list]
    if ((x[1] - x[e]) * ux + (z[1] - z[e]) * uz) / ul >= 0.3 * step then break end
    list[#list] = nil
  end
  if #list == W + 1 and math.abs(gap(N, 1) - step) < 0.02 * step then return false end
  local last = #list
  for k = 1, W + 1 do list[#list + 1] = k end
  local s = { 0 }
  for q = 2, #list do s[q] = s[q - 1] + gap(list[q - 1], list[q]) end
  local total, n, q, new, u = s[#s], 2 * W + 1, 1, {}, {}
  if math.abs(total / n - step) > 0.04 * step and N >= 12 * W then return M.evenSeam(x, y, z, N, 2 * W) end
  for k = 1, n - 1 do
    local t = total * k / n
    while s[q + 1] < t do q = q + 1 end
    local a, b, f = list[q], list[q + 1], (t - s[q]) / math.max(1e-9, s[q + 1] - s[q])
    local ua, ub = a + (q > last and N or 0), b + (q + 1 > last and N or 0)
    u[k] = ua + (ub - ua) * f
    new[k] = { x[a] + (x[b] - x[a]) * f, y[a] + (y[b] - y[a]) * f, z[a] + (z[b] - z[a]) * f }
  end
  for k = 1, n - 1 do
    local j = at(N - W + k)
    x[j], y[j], z[j] = new[k][1], new[k][2], new[k][3]
  end
  return { from = N - W + 1, u = u }
end

function M.run(inp, mode, n0, report, o)
  report = report or function() end
  o = o or {}
  local N, STEP = inp.N, inp.step
  local PX, PZ, SX, SZ, LO, HI = inp.px, inp.pz, inp.sx, inp.sz, inp.lo, inp.hi
  local LAT, BRK, ACC, TS, VCAP = inp.lat, inp.brk, inp.acc, inp.tableStep, inp.vcap
  local NT = #LAT
  local sqrt, floor, min, max = math.sqrt, math.floor, math.min, math.max

  local function idx(i) return ((i - 1) % N) + 1 end
  local function look(t, v)
    local x = v / TS
    if x <= 0 then return t[1] end
    local i = floor(x)
    if i >= NT - 1 then return t[NT] end
    local f = x - i
    return t[i + 1] + (t[i + 2] - t[i + 1]) * f
  end
  local function clampN(j, v) return v < LO[j] and LO[j] or v > HI[j] and HI[j] or v end
  -- Vertical shape of the road (optional inputs, per point): kv = vertical curvature (1/m, + in a compression, where
  -- the road pushes the car up and the tyres carry more than its weight) and sn = slope (sine, + uphill). Extra load
  -- v^2 * kv adds grip at the car's mechanical rate (its grip at 0 m/s per g); a slope helps or hurts braking and
  -- acceleration by g * sn. Without these the road was flat: Eau Rouge (2.6 g of compression) got a brake marker.
  -- xs = cross slope (rise per metre towards the + side, from the road normal): banking towards the inside of a turn
  -- adds g * sin(angle) of lateral capacity, an off-camber turn takes it away (BANK, per point, from the line's turn).
  local KV, SN, XS = inp.kv, inp.sn, inp.xs
  local BANK = {}
  local G0 = 9.81
  local MU, MUB = look(LAT, 0) / G0, look(BRK, 0) / G0
  local function kvAt(j) return KV and KV[j] or 0 end
  local function snAt(j) return SN and SN[j] or 0 end
  local K = {}
  -- friction circle: braking / traction left free while turning (same as PAL.circle in CarLine.lua)
  local function circ(j, v)
    local lat = look(LAT, v) + MU * v * v * kvAt(j) + (BANK[j] or 0)
    if lat <= 0 then return 0 end
    local r = K[j] * v * v / lat
    if r >= 1 then return 0 end
    return sqrt(1 - r * r)
  end
  local function brakeAt(j, v)
    return max(0.1, (look(BRK, v) + MUB * v * v * kvAt(j)) * circ(j, v) + G0 * snAt(j))
  end
  local function accelAt(j, v)
    return look(ACC, v) * circ(j, v) - G0 * snAt(j)
  end

  -- highest speed where the grip covers the curvature at point j (a compression lowers the curvature the tyres feel)
  local function cornerSpeed(j)
    local k, add = K[j] - MU * kvAt(j), BANK[j] or 0
    if k <= 0 or look(LAT, VCAP) + add >= k * VCAP * VCAP then return VCAP end
    local lo, hi = 0, VCAP
    for _ = 1, 22 do
      local mid = (lo + hi) * 0.5
      if look(LAT, mid) + add >= k * mid * mid then lo = mid else hi = mid end
    end
    return lo
  end

  local SMOOTH = inp.smooth or M.SMOOTH
  local n = {}
  local X, Z, D, RAW, VT, VP = {}, {}, {}, {}, {}, {}
  local W = max(2, floor(8 / STEP + 0.5))     -- curvature window, same as the app

  local function pos(j)
    X[j], Z[j] = PX[j] + SX[j] * n[j], PZ[j] + SZ[j] * n[j]
  end
  local function dist(j)
    local b = idx(j + 1)
    local dx, dz = X[b] - X[j], Z[b] - Z[j]
    D[j] = max(0.1, sqrt(dx * dx + dz * dz))
  end
  -- waviness cost of points j0..j1 (see M.SMOOTH): changes of direction are curvature * STEP. From the direction of each
  -- step, not from its length: where the lap closes, the game can leave 12 m or more between the last point and the first,
  -- and with plain second differences that long step cost more than anything else. The tuning bent the line up to 13 m to
  -- the side to make it cheaper (tmm_lausitzring, just after the finish line).
  local wk = SMOOTH / STEP ^ 5
  local function wave(j0, j1)
    if wk <= 0 then return 0 end
    local s, lx, lz = 0, nil, nil
    for t = j0, j1 + 1 do
      local a, b, c = idx(t - 1), idx(t), idx(t + 1)
      local da, db = STEP / D[a], STEP / D[b]
      local ex, ez = (X[c] - X[b]) * db - (X[b] - X[a]) * da, (Z[c] - Z[b]) * db - (Z[b] - Z[a]) * da
      if lx then s = s + (ex - lx) ^ 2 + (ez - lz) ^ 2 end
      lx, lz = ex, ez
    end
    return s * wk
  end
  local function rawCurv(i)
    local a, c = idx(i - W), idx(i + W)
    local abx, abz = X[i] - X[a], Z[i] - Z[a]
    local acx, acz = X[c] - X[a], Z[c] - Z[a]
    local bcx, bcz = X[c] - X[i], Z[c] - Z[i]
    local cross = math.abs(abx * acz - abz * acx)
    local den = sqrt(abx * abx + abz * abz) * sqrt(bcx * bcx + bcz * bcz) * sqrt(acx * acx + acz * acz)
    RAW[i] = den > 1e-6 and (2 * cross / den) or 0
    if XS then
      local side = ((X[a] + X[c]) * 0.5 - X[i]) * SX[i] + ((Z[a] + Z[c]) * 0.5 - Z[i]) * SZ[i]
      local turn = side > 0 and 1 or (side < 0 and -1 or 0)
      local x = XS[i]
      BANK[i] = -G0 * turn * x / sqrt(1 + x * x)
    end
  end
  local function smoothCurv(i)
    local s = 0
    for o = -W, W do s = s + RAW[idx(i + o)] end
    K[i] = s / (2 * W + 1)
  end

  -- whole lap: geometry and speed profile (closed loop, like the app's profileInto)
  local function full()
    for j = 1, N do pos(j) end
    for j = 1, N do dist(j) rawCurv(j) end
    for j = 1, N do smoothCurv(j) VT[j] = cornerSpeed(j) VP[j] = VT[j] end
    for _ = 1, 2 do
      for i = N, 1, -1 do
        local nv = VP[idx(i + 1)]
        local lim = sqrt(nv * nv + 2 * brakeAt(i, nv) * D[i])
        if lim < VP[i] then VP[i] = lim end
      end
      for i = 1, N do
        local pv, j = VP[i], idx(i + 1)
        local lim = sqrt(max(0, pv * pv + 2 * accelAt(i, pv) * D[i]))
        if lim < VP[j] then VP[j] = lim end
      end
    end
    local t = 0
    for j = 1, N do t = t + D[j] / max(1, VP[j]) end
    return t
  end

  -- start: the given line or the AI line, kept inside the edges
  for j = 1, N do n[j] = clampN(j, n0 and n0[j] or 0) end
  local lapStart = full()

  -- 1) least-curvature line inside the edges (biharmonic smoothing: each point goes to where its bend
  --    matches its neighbours'). Coarse to fine: first every 16th point (long arcs settle in a few
  --    cheap passes), then the points in between are filled in and refined, down to every point.
  if mode == 'smooth' then
    -- The points of a level are spread evenly over the lap. Taking every 16th left whatever remained between the last
    -- one and the first (2 points out of 16 at fn_imola), and as the smoothing takes them as evenly spaced, the line
    -- was bent there: up to 4 m to the side on the start/finish straight.
    local sub = {}
    for li, r in ipairs(M.LEVELS) do
      local m, prev = max(5, floor(N / r + 0.5)), sub
      if m > N then m = N end
      sub = {}
      for k = 1, m do sub[k] = floor((k - 1) * N / m) + 1 end
      if li > 1 then
        -- fill in the new points linearly between the previous level's
        local mp, q = #prev, 1
        for k = 1, m do
          local i = sub[k]
          while q < mp and prev[q + 1] <= i do q = q + 1 end
          local a, b = prev[q], prev[q + 1] or prev[1]
          if i ~= a then
            local f = (i - a) / ((q < mp and b or N + 1) - a)
            n[i] = clampN(i, n[a] + (n[b] - n[a]) * f)
          end
        end
      end
      local m = m
      local function sidx(k) return sub[((k - 1) % m) + 1] end
      for _ = 1, math.ceil(M.LEVEL_ITERS[li] * (o.iters or M.ITERS) / M.ITERS) do
        -- point to point: the ends stay on the AI line, they are not neighbours
        for k = inp.open and 3 or 1, inp.open and m - 2 or m do
          local i = sub[k]
          local a, b, a2, b2 = sidx(k - 1), sidx(k + 1), sidx(k - 2), sidx(k + 2)
          local ax, az = PX[a] + SX[a] * n[a], PZ[a] + SZ[a] * n[a]
          local bx, bz = PX[b] + SX[b] * n[b], PZ[b] + SZ[b] * n[b]
          local a2x, a2z = PX[a2] + SX[a2] * n[a2], PZ[a2] + SZ[a2] * n[a2]
          local b2x, b2z = PX[b2] + SX[b2] * n[b2], PZ[b2] + SZ[b2] * n[b2]
          local mx = (4 * (ax + bx) - a2x - b2x) / 6
          local mz = (4 * (az + bz) - a2z - b2z) / 6
          local d = (mx - PX[i] - SX[i] * n[i]) * SX[i] + (mz - PZ[i] - SZ[i] * n[i]) * SZ[i]
          n[i] = clampN(i, n[i] + 0.6 * d)
        end
      end
    end
    return n, lapStart, full()
  end
  local best = lapStart

  -- 2) control points with the spacing formula, on the smoothed line's curvature
  local CPS = {}
  local p = 1
  while p <= N do
    CPS[#CPS + 1] = p
    local L = M.LMAX
    local TOL, LMIN = o.tol or inp.tol or M.TOL, o.lmin or inp.lmin or M.LMIN
    for _ = 1, 6 do
      local kmax = 1e-6
      for o = 0, floor(L / STEP) do kmax = max(kmax, K[idx(p + o)]) end
      local L2 = min(M.LMAX, max(LMIN, sqrt(8 * TOL / kmax)))
      if L2 >= L then break end
      L = L2
    end
    p = p + max(1, floor(L / STEP + 0.5))
  end
  local NC = #CPS

  -- 3) fastest line for this car: nudge one control point at a time, recompute speeds only around the change, keep
  --    it if the lap gets faster. A nudge adds one cubic B-spline (on the control points as knots) to the line: it is
  --    smooth up to the curvature, and spans the two control points on each side. The cosine bump used before had zero
  --    slope at every control point, so neighbouring nudges of opposite sign made S bends (a zig-zag the 16 m
  --    curvature window cannot see; Miami: kinks of 0.86 m between points 2 m apart). A nudge is never clamped to the
  --    edges either (a clamp is a kink): it is shortened to what fits, and skipped if less than a quarter fits.
  local backPts, fwdPts = floor(M.BACK / STEP), floor(M.FWD / STEP)
  local localMode = NC >= 4 and (backPts + fwdPts) * 1.5 < N
  local old = { n = {}, D = {}, RAW = {}, K = {}, VT = {}, VP = {} }

  local function fwdSteps(a, b) return (b - a) % N end

  -- cubic B-spline basis on the knots U[0..4], at x (Cox-de Boor)
  local BS = {}
  local function bspline(x, U)
    for i = 0, 3 do BS[i] = (x >= U[i] and x < U[i + 1]) and 1 or 0 end
    for p = 1, 3 do
      for i = 0, 3 - p do
        local l = U[i + p] > U[i] and (x - U[i]) / (U[i + p] - U[i]) * BS[i] or 0
        local r = U[i + p + 1] > U[i + 1] and (U[i + p + 1] - x) / (U[i + p + 1] - U[i + 1]) * BS[i + 1] or 0
        BS[i] = l + r
      end
    end
    return BS[0]
  end

  -- polish: a few [1 2 1]/4 passes over the offsets, after every sweep. Nudges closer than the 16 m curvature window
  -- leave small S bends the lap model cannot see (Lausitzring, heavy pass: 18 kinks over 5 cm between points 2 m apart,
  -- drawn as a zig-zag; Spa 141). Smoothing them away kept or improved the lap offline; the smoothed line is kept
  -- unless it is slower by more than POLISH_TOL.
  local keep, tmp = {}, {}
  local function polish(tol)
    if (M.POLISH or 0) <= 0 then return end
    for j = 1, N do keep[j] = n[j] end
    local w0 = wave(1, N)
    for _ = 1, M.POLISH do
      for j = 1, N do tmp[j] = (n[idx(j - 1)] + 2 * n[j] + n[idx(j + 1)]) / 4 end
      for j = 1, N do n[j] = clampN(j, tmp[j]) end
    end
    local t = full()
    if t + wave(1, N) <= best + w0 + tol then
      best = t
    else
      for j = 1, N do n[j] = keep[j] end
      best = full()
    end
  end

  local steps, sweeps = o.steps or M.STEPS, o.sweeps or M.SWEEPS
  local passes = {}                       -- how wide the nudges of each sweep are, in control points
  for _, w in ipairs(o.wide or {}) do if NC >= 6 * w then passes[#passes + 1] = w end end
  for _ = 1, sweeps do passes[#passes + 1] = 1 end
  local total, done = 0, 0
  for _, w in ipairs(passes) do total = total + #steps * math.ceil(NC / w) end
  local useSpline = NC >= 5
  local U, Wt = {}, {}
  for _, h in ipairs(steps) do
    for _, wide in ipairs(passes) do
      for c = 1, NC, wide do
        -- the bump of this control point: its support (from c0, span points) and its weight at each point
        local c0, span
        if useSpline then
          c0 = CPS[((c - 1 - 2 * wide) % NC) + 1]
          U[0] = 0
          for q = 1, 4 do U[q] = U[q - 1] + fwdSteps(CPS[((c - 1 + (q - 3) * wide) % NC) + 1], CPS[((c - 1 + (q - 2) * wide) % NC) + 1]) end
          span = U[4]
          local peak = bspline(U[2], U)
          for t = 1, span - 1 do Wt[t] = bspline(t, U) / peak end
        else
          c0 = CPS[((c - 2) % NC) + 1]
          local spanA, spanB = fwdSteps(c0, CPS[c]), fwdSteps(CPS[c], CPS[(c % NC) + 1])
          span = spanA + spanB
          for t = 1, span - 1 do
            if t <= spanA then Wt[t] = 0.5 - 0.5 * math.cos(math.pi * t / spanA)
            else Wt[t] = 0.5 + 0.5 * math.cos(math.pi * (t - spanA) / spanB) end
          end
        end
        for _, sgn in ipairs({ 1, -1 }) do
          -- range of changed points, and of everything that depends on them
          local a0, a1 = c0, c0 + span                              -- n changes in (a0, a1)
          local e0 = a0 - 2 * W - backPts
          local e1 = a1 + 2 * W + fwdPts
          if not localMode then e0, e1 = 1, N end
          local eLen = localMode and (e1 - e0) or N - 1
          if eLen >= N then break end                               -- too short a track for one this wide
          -- back up
          for t = 0, eLen do
            local j = idx(e0 + t)
            old.n[t], old.D[t], old.RAW[t], old.K[t], old.VT[t], old.VP[t] = n[j], D[j], RAW[j], K[j], VT[j], VP[j]
          end
          local oldT = wave(a0 - 2, a1 + 1)
          for t = 0, eLen do local j = idx(e0 + t) oldT = oldT + D[j] / max(1, VP[j]) end
          -- the largest nudge up to h that keeps every point of the bump inside the edges
          local hEff = h
          for t = 1, span - 1 do
            local j, w = idx(c0 + t), Wt[t]
            if w > 1e-6 then
              local room = sgn > 0 and (HI[j] - n[j]) or (n[j] - LO[j])
              if room < hEff * w then hEff = max(0, room / w) end
            end
          end
          local skip = hEff < 0.25 * h
          if not skip then
            for t = 1, span - 1 do
              local j = idx(c0 + t)
              n[j] = clampN(j, n[j] + sgn * hEff * Wt[t])
            end
          end
          local newT
          if skip then
            newT = oldT
          elseif localMode then
            for t = a0 - 1, a1 + 1 do pos(idx(t)) end
            for t = a0 - 2, a1 + 1 do dist(idx(t)) end
            for t = a0 - W, a1 + W do rawCurv(idx(t)) end
            for t = a0 - 2 * W, a1 + 2 * W do
              local j = idx(t)
              smoothCurv(j)
              VT[j] = cornerSpeed(j)
            end
            -- speeds over the window; its ends keep the speeds they had (the rest of the lap is unchanged)
            for t = 0, eLen do local j = idx(e0 + t) VP[j] = VT[j] end
            local jEnd, jStart = idx(e1), idx(e0)
            VP[jEnd] = min(VP[jEnd], old.VP[eLen])
            for t = eLen - 1, 0, -1 do
              local j, nj = idx(e0 + t), idx(e0 + t + 1)
              local nv = VP[nj]
              local lim = sqrt(nv * nv + 2 * brakeAt(j, nv) * D[j])
              if lim < VP[j] then VP[j] = lim end
            end
            VP[jStart] = min(VP[jStart], old.VP[0])
            for t = 0, eLen - 1 do
              local j, nj = idx(e0 + t), idx(e0 + t + 1)
              local pv = VP[j]
              local lim = sqrt(max(0, pv * pv + 2 * accelAt(j, pv) * D[j]))
              if lim < VP[nj] then VP[nj] = lim end
            end
            newT = wave(a0 - 2, a1 + 1)
            for t = 0, eLen do local j = idx(e0 + t) newT = newT + D[j] / max(1, VP[j]) end
          else
            newT = full() + wave(a0 - 2, a1 + 1)
          end
          if newT < oldT - 1e-5 then break end
          for t = 0, eLen do
            local j = idx(e0 + t)
            n[j], D[j], RAW[j], K[j], VT[j], VP[j] = old.n[t], old.D[t], old.RAW[t], old.K[t], old.VT[t], old.VP[t]
          end
          if localMode then for t = a0 - 1, a1 + 1 do pos(idx(t)) end else full() end
        end
        done = done + 1
        report(done / total, 'fastest line')
      end
      best = full()    -- resync the whole lap after every sweep
      polish(M.POLISH_TOL)
    end
  end

  polish(M.POLISH_END_TOL)    -- the last sweep's small nudges leave kinks of their own

  return n, lapStart, best, NC
end

return M
