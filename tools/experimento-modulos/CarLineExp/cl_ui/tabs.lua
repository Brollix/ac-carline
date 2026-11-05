-- Experiment (see ..\..\README.txt): plan B, the same module in the subfolder cl_ui (in case the name `ui`
-- clashes with the CSP global), required as 'cl_ui/tabs'.
local cfg = require('cl_cfg')

local dirHere
do
  local ok, d = pcall(function() return __dirname end)
  dirHere = ok and d or ('error: ' .. tostring(d))
end

local uiKind = type(ui)
local uiHasText = uiKind == 'table' and type(ui.text) == 'function'

return {
  folder = 'cl_ui',
  dir = dirHere,
  uiKind = uiKind,
  uiHasText = uiHasText,
  cfg = cfg,
}
