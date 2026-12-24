-- CSP background worker: computes the speed profile on another CPU core while you drive (see profile.lua). It stays alive
-- for the session, looking at the memory it shares with the app; CSP closes it together with the app.

local profile = require('profile')
local N, top = worker.input.N, worker.input.top
local m = ac.connect(profile.layout(N, top))
m.ack = m.req
m.alive = 1
while true do
  local req = m.req
  if req ~= m.ack then
    profile.serve(m, N, top)
    m.ack = req
  end
  os.sleep(0.02)
end
