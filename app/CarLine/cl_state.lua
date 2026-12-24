-- cl_state: the state shared between CarLine's modules, in one table (St), and the hooks between modules.
-- It only creates the table and its initial values; nothing here runs the app.
--
-- Rules (docs/0.8.x-modularizacion.md, section 3):
--  * Every field has one owner, the module that writes it (St.owners below); the others only read it.
--  * Values that get assigned (numbers, booleans, strings, and tables that are replaced) are always read as
--    St.name, never copied to a local: a copy goes stale.
--  * Tables that are only filled in place (St.P, St.D, ...) keep their identity for good, so a module may alias
--    them once when it loads (local P = St.P) and use the alias in its loops. They are never reassigned.
--  * St.hooks: functions of one module that another module needs but cannot require (it would be a cycle,
--    the dependency only goes downwards). The owner registers them once, before the modules that use them load.
--  * St.pal is the old PAL bag: a table of functions and loose values that every module reads and its owner
--    fills. Splitting it by domain (St.wet, St.traffic, St.probe) is for a later stage.
local Cfg = require('cl_cfg')

local St = {}
St.hooks = {}
St.pal = {}

-- The track: AI line, the line drawn, its geometry and the speed profile (written by the track and profile modules)
St.N = 0                                       -- number of points of the track
St.P, St.D, St.K, St.VT, St.VP, St.VTB = {}, {}, {}, {}, {}, {}
-- P/DA/KA = AI line. PE/D/K = line actually drawn (AI line + your own corners).
St.PE, St.DA, St.KA = {}, {}, {}
St.SAX, St.SAZ = {}, {}                        -- AI line sideways direction (for lateral offsets)
St.OFF = {}                                    -- lateral offset of the drawn line from the AI line (m)
St.VD = {}                                     -- VP as shown: one braking zone per turn (PAL.showSpeeds)
St.VPA = {}                                    -- AI line at the limit (no safety margin) -> virtual time
St.GM = {}                                     -- per-point grip multiplier of the learned corners
St.CAL = { latB = {}, brakeB = {} }              -- learned from the g-forces the car reaches (per car)
St.opt = { line = nil, stage = nil, hasSides = false, co = nil, progress = 0, status = '', lapAI = 0, lapOpt = 0 }

-- What the app has learned or measured while you drive (written by update and by learning)
-- Acceleration the car really has at full throttle, learned per 10 km/h (m/s^2)
St.ACCL = {}
St.accSmooth = 0
St.vTopSeen = 0
St.aiLapT = 0                                  -- AI line virtual lap time
St.bestLapMs = 0                               -- your best lap with this car on this track
St.CORN = {}                                   -- the corners (replaced when the track is built)
St.ZONE = {}                                   -- corner id of each track point
St.pass = nil                                  -- the corner pass being recorded

-- The car and the frame
St.model = nil                                 -- the car's model (carmodel.lua)
St.modelInputs = {}
St.carId = 'car'
St.frameDt = 0.016
St.ready, St.err = false, nil
St.ci, St.v = 1, 0                             -- track point of the car and its speed (m/s)
St.brakeIn = nil
St.hudText, St.hudColor = '', Cfg.C.green
St.nextCornerKmh, St.nextCornerDist = nil, nil
St.saveKey = 'default'

-- The window
St.learnMsg, St.learnMsgTime = '', -100
St.mapMinX, St.mapMaxX, St.mapMinZ, St.mapMaxZ = 0, 1, 0, 1
St.MX, St.MZ = {}, {}                          -- track points rotated for the map
St.mapLayout = nil                             -- cached label positions for the current map size

-- Who writes what. Modules: track (cl_track), profile (cl_profile), learn (cl_learn), model (cl_model),
-- ui (ui\core), main (CarLine.lua: update). Until a module is split out its code is still in CarLine.lua.
-- An "also" is a second writer that is part of the design (a reset or an invalidation), not a second owner.
St.owners = {
  N = 'track', P = 'track', D = 'track', K = 'track', PE = 'track', DA = 'track', KA = 'track',
  SAX = 'track', SAZ = 'track', OFF = 'track', MX = 'track', MZ = 'track', saveKey = 'track', carId = 'track',
  mapMinX = 'track', mapMaxX = 'track', mapMinZ = 'track', mapMaxZ = 'track',
  VT = 'profile', VP = 'profile', VD = 'profile', VTB = 'profile', VPA = 'profile', aiLapT = 'profile',
  GM = 'learn', CORN = 'learn', ZONE = 'learn', pass = 'learn',          -- pass: also track and main reset it
  model = 'model', modelInputs = 'model', CAL = 'model',
  opt = 'track',                                                         -- also grip and main write opt.* fields
  ACCL = 'main', accSmooth = 'main', vTopSeen = 'main', bestLapMs = 'main',   -- learn also resets them
  frameDt = 'main', ready = 'main', err = 'main', ci = 'main', v = 'main', brakeIn = 'main',
  hudText = 'main', hudColor = 'main', nextCornerKmh = 'main', nextCornerDist = 'main',
  learnMsg = 'state', learnMsgTime = 'state',                            -- through St.setMsg
  mapLayout = 'ui',                                                      -- track also clears it
}

-- Helpers that need N or are used everywhere
function St.idx(i) return ((i - 1) % St.N) + 1 end
function St.fwdSteps(from, to) return (to - from) % St.N end

function St.field(obj, name)
  local ok, val = pcall(function() return obj[name] end)
  if ok then return val end
  return nil
end

function St.setMsg(m)
  St.learnMsg = m
  St.learnMsgTime = os.clock()
end

return St
