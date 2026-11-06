-- CSP background worker: computes the fastest line on another CPU core, so the game keeps its FPS.
-- Gets the track, car tables and starting line from CarLine.lua (worker.input; see lineopt.lua),
-- refines the line for the car and returns it to the callback.

local lineopt = require('lineopt')

local last = 0
local function report(fraction, status)
  local now = os.clock()
  if now - last < 0.25 then return end
  last = now
  pcall(ac.broadcastSharedEvent, 'CarLine.lineProgress', { p = fraction, s = status })
  os.sleep(0)     -- lets CSP stop or reload the worker if needed
end

local inp = worker.input
-- inp.heavy: the slower second pass (lineopt.HEAVY), started by CarLine.lua once the normal one is done
local n, lapStart, lapOpt, controlPoints = lineopt.run(inp, 'refine', inp.start, report, inp.heavy and lineopt.HEAVY or nil)
return { n = n, lapStart = lapStart, lapOpt = lapOpt, cps = controlPoints }
