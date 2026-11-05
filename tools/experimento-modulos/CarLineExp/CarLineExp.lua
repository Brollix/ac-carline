-- Experiment for the CarLine modularization (see README.txt in tools\experimento-modulos).
-- Answers, inside the game, what the smoke test cannot: how CSP treats modules in subfolders, ac.storage and
-- __dirname inside a module, and writing to a data subfolder. The result is shown in the window (green = works)
-- and written to experimento.log in the app folder.

local Smain = ac.storage({ runsMain = 0 })
Smain.runsMain = Smain.runsMain + 1

local rows = {}     -- { ok, name, detail }
local function add(ok, name, detail) rows[#rows + 1] = { ok = ok, name = name, detail = tostring(detail or '') } end
local function try(name, fn)
  local ok, a = pcall(fn)
  if not ok then add(false, name, 'error: ' .. tostring(a)) return nil end
  return a
end

-- 1. a flat module in the app folder (like cl_cfg.lua)
local cfgMod = try('require cl_cfg', function() return require('cl_cfg') end)
add(cfgMod ~= nil and type(cfgMod.S) == 'table', 'require("cl_cfg") returns the module', cfgMod and 'ok' or 'failed')

-- 2. ac.storage called from inside a module
if cfgMod then
  add(cfgMod.S.runsCfg == Smain.runsMain, 'ac.storage in a module persists like in the main file',
    string.format('runs counted in the module: %s, in the main file: %s (must be equal and grow by 1 per game start)',
      tostring(cfgMod.S.runsCfg), tostring(Smain.runsMain)))
end

-- 3. __dirname in the main file and inside modules
local dirMain = try('__dirname', function() return __dirname end)
add(type(dirMain) == 'string', '__dirname in the main file', dirMain)
if cfgMod then
  add(cfgMod.dir == dirMain, '__dirname inside cl_cfg is the same folder', cfgMod.dir)
end

-- 4. modules in subfolders: ui/ (the plan) and cl_ui/ (plan B), with the `ui` global of CSP untouched
for _, d in ipairs({ 'ui', 'cl_ui' }) do
  local m = try('require ' .. d .. '/tabs', function() return require(d .. '/tabs') end)
  add(m ~= nil, "require('" .. d .. "/tabs') loads a module from the subfolder", m and 'ok' or 'failed')
  if m then
    add(m.dir == dirMain, '__dirname inside ' .. d .. '/tabs is the app folder (not the subfolder)', m.dir)
    add(m.uiKind == 'table' and m.uiHasText, 'the CSP global `ui` still works inside ' .. d .. '/tabs',
      'type(ui) = ' .. tostring(m.uiKind) .. ', ui.text is ' .. (m.uiHasText and 'a function' or 'missing'))
    add(m.cfg == cfgMod, d .. '/tabs gets the same cl_cfg table as the main file (require cache)',
      m.cfg == cfgMod and 'same table' or 'a different table')
  end
end
add(type(ui) == 'table' and type(ui.text) == 'function', 'the CSP global `ui` still works in the main file after requiring ui/tabs', 'type(ui) = ' .. type(ui))

-- 5. the dot form, in case the slash form is not accepted
local dotMod = try("require('ui.tabs')", function() return require('ui.tabs') end)
add(dotMod ~= nil, "require('ui.tabs') (dot form) also loads (informative, not needed)", dotMod and 'ok' or 'failed')

-- 6. writing to data/ : the folder is not there the first time
local dataDir = (dirMain or '.') .. '/data'
local file = dataDir .. '/experimento.txt'
local before = try('read previous', function() return io.load(file) end)
local text = 'written ' .. os.date('%Y-%m-%d %H:%M:%S')
local savedDirect = pcall(io.save, file, text)
local back = try('read back', function() return io.load(file) end)
local direct = savedDirect and back == text
add(direct, 'io.save creates data/experimento.txt when data/ does not exist yet',
  direct and 'yes, directly' or 'no: the folder has to be created first')
if not direct then
  local made = pcall(function() io.createDir(dataDir) end)
  local saved2 = pcall(io.save, file, text)
  local back2 = try('read back 2', function() return io.load(file) end)
  add(made and saved2 and back2 == text, 'io.createDir(data) then io.save works',
    (made and 'createDir ok' or 'createDir failed') .. ', ' .. ((saved2 and back2 == text) and 'save ok' or 'save failed'))
end
add(type(before) == 'string' and #before > 0, 'the file from the previous game start is still there (second start onwards)',
  type(before) == 'string' and ('previous content: ' .. before) or 'nothing found (normal on the very first start)')

-- the same results in a file, for pasting
do
  local out = { 'CarLineExp ' .. os.date('%Y-%m-%d %H:%M:%S') }
  for _, r in ipairs(rows) do out[#out + 1] = (r.ok and 'PASS ' or 'FAIL ') .. r.name .. ' | ' .. r.detail end
  pcall(io.save, (dirMain or '.') .. '/experimento.log', table.concat(out, '\n') .. '\n')
end

local green, red = rgbm(0.30, 0.85, 0.40, 1), rgbm(1.00, 0.25, 0.20, 1)
function windowExp()
  ui.textWrapped('CarLine modularization experiment. Green = works. Restart the game and open this window again: the runs line must grow by 1 and the line about the previous game start must turn green. Everything is also in experimento.log in this app folder.')
  ui.separator()
  for _, r in ipairs(rows) do
    ui.textColored((r.ok and 'PASS  ' or 'FAIL  ') .. r.name, r.ok and green or red)
    ui.textWrapped('      ' .. r.detail)
  end
end
