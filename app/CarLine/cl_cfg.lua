-- cl_cfg: the saved options (S, in ac.storage), the colours and the constants shared by the modules.
-- The only module that does something when it loads: it creates S (checked in the game: ac.storage called
-- from a module persists like from the main file).
local Cfg = {}

Cfg.S = ac.storage({
  show = true,
  tab = 1,
  style = 4,          -- 1 = blocks, 2 = arrows, 3 = solid line, 4 = chevrons
  optimal = true,     -- draw the fastest line for this car (computed) instead of the track's AI line
  edge = 0.2,         -- optimal line: room kept between the tyres and the track edge (m)
  wallClear = 0.5,    -- optimal line: room kept between the tyres and a wall (m); walls are found by ray, see readSides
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
  safety = 1.00,      -- corner speed margin (1.00 = on the limit)
  brakeSafety = 1.00, -- braking margin (1.00 = braking at the limit)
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
  smooth = 0.5,       -- how much the tuning avoids a wavy line (0 = fastest, 1 = smoothest; see PAL.smoothing)
  lockLine = false,   -- the line keeps its shape: your own trajectory never replaces it (speeds keep learning)
  hideReplay = true,  -- no line in replays (nothing is ever learned from a replay)
  hideGameLine = true, -- turn off the game's own ideal line (it overlaps ours)
  soloOnly = true,    -- learn speed from your passes only when no other car is on track (the line keeps learning)
  probe = false,      -- log the physics surface across the track every 30 m to probe.log (Diagnostics)
  pace2 = false,      -- the old default margins (0.95) were moved to the new ones (see below)
  configSeen = false, -- the CarLine window (all the settings) has been opened once: the HUD stops pointing at it
  edgeLog = false,    -- wet edge test: log tyre slip by distance to the track edge to wetedge_*.log (Diagnostics)
  fallSpeed = 10,     -- rise/fall animation speed
  page = 1,
})

-- 0.95 was the default up to 0.8.0 and too cautious: cars were measured cornering 11-22% harder than their data says
if not Cfg.S.pace2 then
  Cfg.S.pace2 = true
  if math.abs(Cfg.S.safety - 0.95) < 0.001 and math.abs(Cfg.S.brakeSafety - 0.95) < 0.001 then
    Cfg.S.safety, Cfg.S.brakeSafety = 1.00, 1.00
  end
end

-- Constants shared by several modules
Cfg.STEP = 2.0          -- metres between line points
Cfg.AERO_C = 0.0016     -- extra accel per (m/s)^2 at aero = 1 (approx. GT3)
Cfg.G = 9.81
Cfg.VCAP = 420 / 3.6    -- above any car's top speed, so straights never turn red
Cfg.WINDOW_M = 60       -- corner detection: lowest corner speed within this distance (m); the only fixed distance left
Cfg.PROMINENCE = 1.12   -- corner detection: the speed reached before it must be this much above the corner's (ratio)
Cfg.INFLUENCE = 1.25    -- a corner affects the road while the speed limit stays below this x its apex speed (ratio)
Cfg.PAL_STEPS = 128      -- colour steps from clear to brake (fine enough that no banding or stair-steps show)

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
C.violet = rgbm(0.72, 0.52, 1.00, 1)

Cfg.C = C

return Cfg
