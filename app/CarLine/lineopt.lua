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
-- Optional o = { iters, steps, sweeps } overrides M.ITERS, M.STEPS and M.SWEEPS (quick passes, tests).

local M = {}

-- Control point spacing. A straight chord of length L across a curve of radius R strays L^2 / (8R) from it,
-- so the longest spacing that keeps the line within TOL of a smooth curve is L = sqrt(8 * TOL * R)
-- = sqrt(8 * TOL / curvature). Dense in corners, sparse on straights.
M.TOL = 0.05        -- m
M.LMIN = 6          -- m
M.LMAX = 80         -- m

M.LEVELS = { 16, 8, 4, 2, 1 }           -- smoothing: every 16th point, then every 8th... then all
M.LEVEL_ITERS = { 120, 80, 40, 20, 10 } -- passes at each level (coarse ones are cheap)
M.ITERS = 100                           -- o.iters scales LEVEL_ITERS (100 = as listed)
M.STEPS = { 0.8, 0.4, 0.2, 0.1 }   -- sideways nudges tried in the fastest-line stage (m)
M.SWEEPS = 2
M.BACK = 400        -- m of track before a change whose speeds are recomputed (braking reaches back)
M.FWD = 900         -- m after it (acceleration reaches further)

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

  local function cornerSpeed(k)
    if look(LAT, VCAP) >= k * VCAP * VCAP then return VCAP end
    local lo, hi = 0, VCAP
    for _ = 1, 22 do
      local mid = (lo + hi) * 0.5
      if look(LAT, mid) >= k * mid * mid then lo = mid else hi = mid end
    end
    return lo
  end

  local n = {}
  local X, Z, D, RAW, K, VT, VP = {}, {}, {}, {}, {}, {}, {}
  local W = max(2, floor(8 / STEP + 0.5))     -- curvature window, same as the app

  local function pos(j)
    X[j], Z[j] = PX[j] + SX[j] * n[j], PZ[j] + SZ[j] * n[j]
  end
  local function dist(j)
    local b = idx(j + 1)
    local dx, dz = X[b] - X[j], Z[b] - Z[j]
    D[j] = max(0.1, sqrt(dx * dx + dz * dz))
  end
  local function rawCurv(i)
    local a, c = idx(i - W), idx(i + W)
    local abx, abz = X[i] - X[a], Z[i] - Z[a]
    local acx, acz = X[c] - X[a], Z[c] - Z[a]
    local bcx, bcz = X[c] - X[i], Z[c] - Z[i]
    local cross = math.abs(abx * acz - abz * acx)
    local den = sqrt(abx * abx + abz * abz) * sqrt(bcx * bcx + bcz * bcz) * sqrt(acx * acx + acz * acz)
    RAW[i] = den > 1e-6 and (2 * cross / den) or 0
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
    for j = 1, N do smoothCurv(j) VT[j] = cornerSpeed(K[j]) VP[j] = VT[j] end
    for _ = 1, 2 do
      for i = N, 1, -1 do
        local nv = VP[idx(i + 1)]
        local lim = sqrt(nv * nv + 2 * look(BRK, nv) * D[i])
        if lim < VP[i] then VP[i] = lim end
      end
      for i = 1, N do
        local pv, j = VP[i], idx(i + 1)
        local lim = sqrt(pv * pv + 2 * look(ACC, pv) * D[i])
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
    local sub = {}
    for li, r in ipairs(M.LEVELS) do
      local m = 0
      for i = 1, N, r do m = m + 1 sub[m] = i end
      if li > 1 then
        -- fill the new points linearly from the previous level's points
        local pr = M.LEVELS[li - 1]
        for k = 1, m do
          local i = sub[k]
          local off = (i - 1) % pr
          if off ~= 0 then
            local a = i - off
            local b = a + pr > N and 1 or a + pr
            local f = off / ((b == 1 and N + 1 or b) - a)
            n[i] = clampN(i, n[a] + (n[b] - n[a]) * f)
          end
        end
      end
      local function sidx(k) return sub[((k - 1) % m) + 1] end
      for _ = 1, math.ceil(M.LEVEL_ITERS[li] * (o.iters or M.ITERS) / M.ITERS) do
        for k = 1, m do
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
    for _ = 1, 6 do
      local kmax = 1e-6
      for o = 0, floor(L / STEP) do kmax = max(kmax, K[idx(p + o)]) end
      local L2 = min(M.LMAX, max(M.LMIN, sqrt(8 * M.TOL / kmax)))
      if L2 >= L then break end
      L = L2
    end
    p = p + max(1, floor(L / STEP + 0.5))
  end
  local NC = #CPS

  -- 3) fastest line for this car: nudge one control point at a time (the line between control points
  --    follows a cosine blend), recompute speeds only around the change, keep it if the lap gets faster
  local backPts, fwdPts = floor(M.BACK / STEP), floor(M.FWD / STEP)
  local localMode = NC >= 4 and (backPts + fwdPts) * 1.5 < N
  local old = { n = {}, D = {}, RAW = {}, K = {}, VT = {}, VP = {} }

  local function fwdSteps(a, b) return (b - a) % N end

  local steps, sweeps = o.steps or M.STEPS, o.sweeps or M.SWEEPS
  local total, done = #steps * sweeps * NC, 0
  for _, h in ipairs(steps) do
    for _ = 1, sweeps do
      for c = 1, NC do
        local cPrev, cMe, cNext = CPS[((c - 2) % NC) + 1], CPS[c], CPS[(c % NC) + 1]
        local spanA, spanB = fwdSteps(cPrev, cMe), fwdSteps(cMe, cNext)
        for _, sgn in ipairs({ 1, -1 }) do
          -- range of changed points, and of everything that depends on them
          local a0, a1 = cPrev, cPrev + spanA + spanB              -- n changes in (a0, a1)
          local e0 = a0 - 2 * W - backPts
          local e1 = a1 + 2 * W + fwdPts
          if not localMode then e0, e1 = 1, N end
          local eLen = localMode and (e1 - e0) or N - 1
          -- back up
          for t = 0, eLen do
            local j = idx(e0 + t)
            old.n[t], old.D[t], old.RAW[t], old.K[t], old.VT[t], old.VP[t] = n[j], D[j], RAW[j], K[j], VT[j], VP[j]
          end
          local oldT = 0
          for t = 0, eLen do local j = idx(e0 + t) oldT = oldT + D[j] / max(1, VP[j]) end
          -- nudge
          for t = 1, spanA + spanB - 1 do
            local j = idx(cPrev + t)
            local w
            if t <= spanA then w = 0.5 - 0.5 * math.cos(math.pi * t / spanA)
            else w = 0.5 + 0.5 * math.cos(math.pi * (t - spanA) / spanB) end
            n[j] = clampN(j, n[j] + sgn * h * w)
          end
          local newT
          if localMode then
            for t = a0 - 1, a1 + 1 do pos(idx(t)) end
            for t = a0 - 2, a1 + 1 do dist(idx(t)) end
            for t = a0 - W, a1 + W do rawCurv(idx(t)) end
            for t = a0 - 2 * W, a1 + 2 * W do
              local j = idx(t)
              smoothCurv(j)
              VT[j] = cornerSpeed(K[j])
            end
            -- speeds over the window; its ends keep the speeds they had (the rest of the lap is unchanged)
            for t = 0, eLen do local j = idx(e0 + t) VP[j] = VT[j] end
            local jEnd, jStart = idx(e1), idx(e0)
            VP[jEnd] = min(VP[jEnd], old.VP[eLen])
            for t = eLen - 1, 0, -1 do
              local j, nj = idx(e0 + t), idx(e0 + t + 1)
              local nv = VP[nj]
              local lim = sqrt(nv * nv + 2 * look(BRK, nv) * D[j])
              if lim < VP[j] then VP[j] = lim end
            end
            VP[jStart] = min(VP[jStart], old.VP[0])
            for t = 0, eLen - 1 do
              local j, nj = idx(e0 + t), idx(e0 + t + 1)
              local pv = VP[j]
              local lim = sqrt(pv * pv + 2 * look(ACC, pv) * D[j])
              if lim < VP[nj] then VP[nj] = lim end
            end
            newT = 0
            for t = 0, eLen do local j = idx(e0 + t) newT = newT + D[j] / max(1, VP[j]) end
          else
            newT = full()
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
    end
  end

  return n, lapStart, best, NC
end

return M
