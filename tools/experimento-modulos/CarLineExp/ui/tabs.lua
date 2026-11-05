-- Experiment (see ..\..\README.txt): a module in the subfolder ui, required as 'ui/tabs'.
-- It reads what the future ui\tabs.lua needs: the CSP global `ui` (the folder name must not hide it),
-- __dirname, and a core module required from inside a subfolder module.
local cfg = require('cl_cfg')

local dirHere
do
  local ok, d = pcall(function() return __dirname end)
  dirHere = ok and d or ('error: ' .. tostring(d))
end

local uiKind = type(ui)
local uiHasText = uiKind == 'table' and type(ui.text) == 'function'

return {
  folder = 'ui',
  dir = dirHere,
  uiKind = uiKind,
  uiHasText = uiHasText,
  cfg = cfg,        -- the same table as require('cl_cfg') in the main file, if modules are cached by name
}
