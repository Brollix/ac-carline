-- Experiment (see ..\README.txt): a module that creates the saved options, like the future cl_cfg.lua.
-- Loading it counts one run in `runsCfg`: if that number grows by 1 every time the game starts, ac.storage
-- called from a module persists just like it does from the main file.
local S = ac.storage({
  runsCfg = 0,
})
S.runsCfg = S.runsCfg + 1

local dirInCfg
do
  local ok, d = pcall(function() return __dirname end)
  dirInCfg = ok and d or ('error: ' .. tostring(d))
end

return { S = S, dir = dirInCfg }
