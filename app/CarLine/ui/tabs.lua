-- ui/tabs: the tabs, the settings sections and the two windows (the main one and the compact HUD).
-- Reads the shared state from cl_state (St); the calls into the rest of the app come in as hooks.
local Cfg = require('cl_cfg')
local St = require('cl_state')
local Log = require('cl_log')
local S, C = Cfg.S, Cfg.C
local PAL = St.pal
local opt = St.opt
local field, setMsg = St.field, St.setMsg
-- functions that still live in CarLine.lua, registered by it before this module loads (St.hooks)
local applyLines, buildPalette, computeProfile, applyGM, saveLearning, resetCorners, finishTrack, startOptimizer = St.hooks.applyLines, St.hooks.buildPalette, St.hooks.computeProfile, St.hooks.applyGM, St.hooks.saveLearning, St.hooks.resetCorners, St.hooks.finishTrack, St.hooks.startOptimizer
local Core = require('ui/core')
local recomputeAll, tip = St.hooks.recomputeAll, Core.tip
local offY, availW, header, hint, section, slider, toggle, guide, drawBrakeBar, hud, drawMap, cornersTable = Core.offY, Core.availW, Core.header, Core.hint, Core.section, Core.slider, Core.toggle, Core.guide, Core.drawBrakeBar, Core.hud, Core.drawMap, Core.cornersTable
local STYLE_NAMES = { 'Blocks', 'Arrows', 'Line', 'Chevrons' }

-- Button that shows as selected (filled green) when active
local hasStyleColor = ui.pushStyleColor ~= nil and ui.StyleColor ~= nil
local function choiceButton(label, selected, w)
  local pushed = 0
  if selected and hasStyleColor then
    local ok = pcall(function()
      ui.pushStyleColor(ui.StyleColor.Button, rgbm(0.18, 0.55, 0.28, 1))
      pushed = pushed + 1
      ui.pushStyleColor(ui.StyleColor.ButtonHovered, rgbm(0.22, 0.65, 0.33, 1))
      pushed = pushed + 1
      ui.pushStyleColor(ui.StyleColor.ButtonActive, rgbm(0.15, 0.48, 0.24, 1))
      pushed = pushed + 1
    end)
    if not ok then end
  end
  local text = label
  if selected and pushed == 0 then text = '> ' .. label .. ' <' end
  local clicked = ui.button(text, vec2(w, 0))
  if pushed > 0 then ui.popStyleColor(pushed) end
  return clicked
end

-- How close to the limit the line asks you to drive: both margins at once. The separate ones are in Setup > Car.
local PACE = { { 'Cautious', 0.95, 0.95 }, { 'Normal', 1.00, 1.00 }, { 'Aggressive', 1.08, 1.06 } }
local function pace()
  ui.text('Braking and corner speed')
  local bw = math.floor((availW() - 8 * (#PACE - 1)) / #PACE)
  local custom = true
  for i, p in ipairs(PACE) do
    if i > 1 then ui.sameLine() end
    local on = math.abs(S.safety - p[2]) < 0.004 and math.abs(S.brakeSafety - p[3]) < 0.004
    if on then custom = false end
    if choiceButton(p[1] .. '##pace', on, bw) and not on then
      S.safety, S.brakeSafety = p[2], p[3]
      recomputeAll()
    end
  end
  if custom then hint(string.format('Custom: corners %.0f%%, braking %.0f%% of the limit', S.safety * 100, S.brakeSafety * 100)) end
end

-- State of the line, in one row
local function lineStatus()
  if not S.optimal then
    hint("The track's AI line")
  elseif not opt.line then
    ui.textColored('Not available: ' .. tostring(opt.status), C.orange)
  elseif opt.running then
    ui.textColored(string.format('Tuning for this car: %.0f%%', opt.progress * 100), C.info)
  else
    local gain = (opt.lapAI > 0 and opt.lapOpt > 0) and string.format(': %.2f s faster than the AI line', opt.lapAI - opt.lapOpt) or ''
    ui.textColored('Line ready' .. gain, C.green)
  end
end

-- First tab: only what a driver changes while driving
local function tabDrive()
  offY(4)
  toggle('show', 'Show line')
  ui.sameLine()
  hint('  Ctrl+Shift+D')
  toggle('brakeMark', 'Brake point marker', 'A circle where you should brake. It fades as less braking is needed: ease off the brake with it.')
  offY(6)
  pace()
  offY(6)
  if S.optimal and opt.hasSides then
    ui.text('Line smoothness')
    slider('smooth', 'Smoothing', 0, 1, '%.2f', nil, 'Low: the fastest line, with more small changes. High: a cleaner, rounder line, a little slower. The line is tuned again shortly after you let go.')
  end
  toggle('lockLine', 'Lock the line', 'The line keeps its shape and only learns speed and braking. Off: in a corner where you are faster on your own line twice, it takes yours.')
  lineStatus()
  if St.model and St.model.info.generic then
    ui.textColored('Car data protected: learning from your driving', C.orange)
    local v = 150 / 3.6
    hint(string.format('Now %.2f g in corners and %.2f g braking at 150 km/h. It rises as you push.', St.model.lat(v) / 9.81, St.model.brake(v) / 9.81))
  end
  if S.hideGameLine and PAL.idealOn then ui.textColored("The game's own ideal line is on: press I", C.orange) end
  if S.soloOnly and (PAL.trafficN or 0) > 0 then hint('Other cars on track: not learning speed right now') end
  offY(6)
  section('What do the colours mean?', false, guide)
end

local function fmtLap(t)
  local m = math.floor(t / 60)
  return string.format('%d:%06.3f', m, t - m * 60)
end

-- Sector times of the main car. The game keeps them as 0-based arrays in milliseconds; this gives seconds per
-- sector (0 = no time yet) and how many there are.
local function readSplits(arr)
  local out, n = {}, 0
  if arr then
    local okN, cnt = pcall(function() return #arr end)
    n = okN and type(cnt) == 'number' and cnt or 0
    for i = 0, n - 1 do
      local okV, x = pcall(function() return arr[i] end)
      out[i + 1] = (okV and type(x) == 'number' and x > 0) and x / 1000 or 0
    end
  end
  return out, n
end

local function fmtSec(x)
  if x <= 0 then return '   -   ' end
  if x < 60 then return string.format('%7.3f', x) end
  return fmtLap(x)
end

-- Sector table: this lap so far, last lap, best, and last against best. False if the track has no sectors.
local function sectorsTable()
  local okC, car = pcall(ac.getCar, 0)
  if not okC or not car then return false end
  local cur, nc = readSplits(field(car, 'currentSplits'))
  local last, nl = readSplits(field(car, 'lastSplits'))
  local best, nb = readSplits(field(car, 'bestSplits'))
  local n = math.max(nc, nl, nb)
  if n < 2 then return false end
  -- the game may give running totals instead of sector times: if the last one adds up to the last lap, take
  -- the differences
  local lapPrev = (field(car, 'previousLapTimeMs') or 0) / 1000
  if lapPrev > 10 and nl >= 2 and last[nl] > 0 then
    local rising = true
    for i = 2, nl do if last[i] <= last[i - 1] then rising = false end end
    PAL.cumSplits = rising and math.abs(last[nl] - lapPrev) < 0.015 * lapPrev
  end
  if PAL.cumSplits then
    for _, arr in ipairs({ last, cur }) do
      for i = n, 2, -1 do
        if arr[i] and arr[i] > 0 and arr[i - 1] and arr[i - 1] > 0 then arr[i] = arr[i] - arr[i - 1] end
      end
    end
  end
  ui.pushFont(ui.Font.Monospace)
  ui.textColored('Sector   Now      Last     Best      Gap', C.title)
  local sumBest, allBest = 0, true
  for i = 1, n do
    local l, b = last[i] or 0, best[i] or 0
    local gap = (l > 0 and b > 0) and l - b or nil
    ui.textColored(string.format('S%-2d   %s %s %s  ', i, fmtSec(cur[i] or 0), fmtSec(l), fmtSec(b)), C.grey)
    ui.sameLine(0, 0)
    ui.textColored(gap and string.format('%+6.2f', gap) or '    - ', gap and (gap <= 0.005 and C.green or (gap < 0.5 and C.yellow or C.orange)) or C.grey)
    if b > 0 then sumBest = sumBest + b else allBest = false end
  end
  ui.popFont()
  if allBest and sumBest > 0 then
    ui.textColored('Best sectors added up  ' .. fmtLap(sumBest), C.violet)
  end
  return true
end

local function tabLaps()
  -- Ideal: the lap time of the line being drawn, at the limit of this car (no margins), so it is a target
  -- more than something to match. Falls back to the reference line when the car's own line isn't there.
  local ideal = (S.optimal and opt.lapOpt > 0) and opt.lapOpt or St.aiLapT
  ui.textColored('Ideal      ' .. fmtLap(ideal), C.violet)
  if St.bestLapMs > 0 then
    local gap = St.bestLapMs / 1000 - ideal
    ui.textColored('Your best  ' .. fmtLap(St.bestLapMs / 1000), C.grey)
    ui.textColored(string.format('Gap        %+.2f s', gap), gap <= 0 and C.green or (gap < 2 and C.yellow or C.orange))
  else
    hint('Your best lap shows up after you finish a lap.')
  end
  header('Sectors')
  if not sectorsTable() then hint('This track has no sector times.') end

  -- learning is automatic and always on: this is only to look at it
  offY(6)
  local up = 0
  for _, c in ipairs(St.CORN) do if (c.mult or 1) > 1.005 or (c.bmult or 1) > 1.005 then up = up + 1 end end
  header('Learning')
  ui.text(string.format('Faster than predicted in %d of %d corners', up, #St.CORN))
  hint('Take a corner cleanly above the line and it moves up to your speed.')
  section('Corner by corner', false, function()
    cornersTable()
    offY(6)
    if ui.button('Reset learning') then
      resetCorners()
      applyGM()
      applyLines()
      computeProfile()
      saveLearning()
      setMsg('Learning reset for this car and track')
    end
    section('Track map', false, function()
      local ok, e = pcall(drawMap, math.floor(availW()), 240)
      if not ok then ui.text('Map unavailable: ' .. tostring(e)) end
    end)
  end)
end

-- Three colour buttons (click to pick) and a reset
local DEFAULT_COLORS = {
  colGo = { 0.05, 0.85, 0.00 }, colWarn = { 1.00, 0.85, 0.00 }, colBrake = { 1.00, 0.04, 0.02 },
  markCol = { 0.75, 0.30, 1.00 },
}
local PICKER_FLAGS = ui.ColorPickerFlags and (ui.ColorPickerFlags.NoAlpha + ui.ColorPickerFlags.NoSidePreview) or nil
local function colors()
  for i, item in ipairs({ { 'colGo', 'Clear' }, { 'colWarn', 'Ready' }, { 'colBrake', 'Brake' }, { 'markCol', 'Brake marker' } }) do
    if i % 2 == 0 then ui.sameLine(0, 24) end
    local key = item[1]
    -- the swatch opens a colour picker popup; the picker edits the colour in place
    if ui.colorButton('##' .. key, S[key], PICKER_FLAGS, vec2(22, 22)) then
      buildPalette()
    end
    if ui.itemClicked(ui.MouseButton.Left) then
      ui.popup(function()
        if ui.colorPicker('##pick' .. key, S[key], PICKER_FLAGS) then
          S[key] = rgb(S[key].r, S[key].g, S[key].b)      -- edited in place it is not saved
          buildPalette()
        end
      end)
    end
    ui.sameLine(0, 4)
    ui.text(item[2])
  end
  offY(2)
  if ui.button('Reset colours##colors') then
    for key, d in pairs(DEFAULT_COLORS) do S[key] = rgb(d[1], d[2], d[3]) end
    buildPalette()
  end
end

local function tuning()
  slider('safety', 'Corner margin', 0.80, 1.15, '%.2f', 'profile')
  slider('brakeSafety', 'Braking margin', 0.80, 1.15, '%.2f', 'profile')
  hint('1.00 = the limit the car data gives. Warns too late: lower it. Too early: raise it.')
  offY(4)
  if St.model then
    slider('gripMult', 'Grip', 0.70, 1.30, 'x%.2f', 'profile')
    slider('brakeMult', 'Braking', 0.70, 1.30, 'x%.2f', 'profile')
  else
    ui.textColored('Car data not available, using manual values', C.orange)
    slider('gripG', 'Lateral grip', 0.8, 2.5, '%.2f g', 'profile')
    slider('brakeG', 'Braking', 0.8, 2.5, '%.2f g', 'profile')
    slider('aero', 'Downforce', 0.0, 2.0, '%.2fx', 'profile')
  end
end

local function wet()
  slider('wetLoss', 'Grip loss (slicks)', 0.0, 1.2, '%.2f', 'profile')
  slider('wetClear', 'Distance from the edges', 0.0, 3.0, '%.1f m')
end

-- What the app is reading (sky, grip, water): for tuning night and wet weather
local function diagnostics()
  hint(string.format('sky %s  night %.0f%%  now %.1f  (d: %.1f  n: %.1f)',
    PAL.sky and string.format('%.4f', PAL.sky) or 'n/a', (PAL.night or 0) * 100,
    PAL.m or 0, PAL.dayB or 0, PAL.nightB or 0))
  local okG, simG = pcall(ac.getSim)
  local function num(k, f) local v = okG and simG and simG[k] return type(v) == 'number' and string.format(f, v) or 'n/a' end
  hint(string.format('grip %s  wetness %s  water %s  rain %s', num('roadGrip', '%.3f'), num('rainWetness', '%.2f'),
    num('rainWater', '%.2f'), num('rainIntensity', '%.2f')))
  hint(string.format('model grip used: %s', St.modelInputs and St.modelInputs.roadGrip and string.format('%.3f', St.modelInputs.roadGrip) or 'none (1.0)'))
  toggle('probe', 'Log surface probe to probe.log')
  if S.probe then hint(string.format('probe: %d samples (every 30 m, saved every 10 s)', PAL.probeLines and #PAL.probeLines or 0)) end
  toggle('edgeLog', 'Wet edge test: log slip by distance to the edge')
  if S.edgeLog then
    local E = PAL.edgeT
    hint(string.format('wet edge test: %.0f s cornering (%.0f s wet), file wetedge_c%03d_*.log, saved every 10 s',
      E and E.sec or 0, E and E.wetSec or 0, math.floor(S.wetClear * 100 + 0.5)))
  end
end

local function tabLook()
  offY(4)
  ui.text('Style')
  local bw = math.floor((availW() - 8 * (#STYLE_NAMES - 1)) / #STYLE_NAMES)
  local style = math.floor(S.style + 0.5)
  for i = 1, #STYLE_NAMES do
    if i > 1 then ui.sameLine() end
    if choiceButton(STYLE_NAMES[i], style == i, bw) then S.style = i end
  end
  if style ~= 3 then toggle('domino', '3D domino (red blocks stand up)') end
  offY(4)
  slider('ahead', 'Distance ahead', 100, 3000, '%.0f m')
  slider('bright', 'Brightness', 0.3, 15.0, '%.1f', 'palette')

  section('Colours', true, colors)

  section('Shape and size', false, function()
    local wk = ({ 'blkW', 'arrW', 'lineW', 'chvW' })[style]
    local lo, hi = 0.10, 2.00
    if style == 3 then lo, hi = 0.05, 1.50 elseif style == 4 then lo, hi = 0.20, 3.00 end
    slider(wk, 'Width', lo, hi, '%.2f m', style ~= 3 and 'shapes' or nil)
    if style == 3 then slider('waveH', 'Wave height (red part)', 0.0, 1.5, '%.2f m') end
    if style == 2 then slider('arrArm', 'Thickness', 0.05, 0.60, '%.2f m', 'shapes') end
    if style == 4 then
      slider('chvArm', 'Thickness', 0.05, 0.60, '%.2f m', 'shapes')
      slider('gap', 'Spacing', 2, 12, '%.0f m')
    end
    slider('height', 'Height', 0.00, 0.50, '%.2f m', 'geometry')
    slider('warnShare', 'Ready zone (yellow)', 10, 150, '%.0f%%')
  end)

  section('Night', false, function()
    slider('nightBright', 'Brightness at night', 0.3, 15.0, '%.1f', 'palette')
    toggle('nightPreview', 'Preview night')
  end)

  section('Brake marker', false, function()
    slider('markCount', 'Markers at once', 1, 4, '%.0f', nil, 'How many brake markers show: the nearest ones. With 1 you only see the next corner.')
    slider('markW', 'Size', 0.5, 10.0, '%.1f m')
    slider('markX', 'Side (+ right)', -10.0, 10.0, '%.1f m')
    slider('markY', 'Up / down', -0.30, 3.00, '%.2f m')
    slider('markF', 'Forward / back', -30.0, 30.0, '%.0f m')
    toggle('markShrink', 'Fade as braking eases', 'The circle fades as the braking still needed gets smaller: ease off the brake with it.')
    toggle('markGear', 'Show the gear to drop to', 'The number in the circle: the gear to be in for that corner.')
    if S.markGear then slider('markGearSize', 'Gear number size', 0.3, 2.0, '%.1fx') end
    toggle('markPreview', 'Preview: show it on the line ahead of the car')
    if S.markPreview then slider('markPrev', 'Preview distance', 5.0, 60.0, '%.0f m') end
    if ui.button('Reset marker##mark') then
      S.markX, S.markY, S.markF, S.markW, S.markCount, S.markGearSize = 0, 0, 0, 4.0, 1, 0.7
    end
  end)
end

-- Signature: author and where to reach them. The version is read from manifest.ini, so it never goes stale.
PAL.credits = { app = 'CarLine', author = 'Brollix', discord = 'Brollix', github = 'https://github.com/Brollix/ac-carline' }
local function appVersion()
  if PAL.version then return PAL.version end
  local ok, text = pcall(function() return io.load(__dirname .. '/manifest.ini') end)
  PAL.version = (ok and type(text) == 'string' and text:match('VERSION%s*=%s*([%w%.%-]+)')) or 'dev'
  return PAL.version
end

local function tabAbout()
  local c = PAL.credits
  header('About')
  ui.text(c.app .. ' v' .. appVersion())
  hint('Made by ' .. c.author)
  offY(6)
  header('Feedback')
  ui.text('Discord: ' .. c.discord)
  ui.sameLine()
  if ui.button('Copy##discord') then pcall(ac.setClipboardText, c.discord) end
  hint('Bugs, ideas or how it drives for you: find me there.')
  offY(6)
  header('GitHub')
  if ui.button('Open##github') then pcall(os.openURL, c.github) end
  ui.sameLine()
  if ui.button('Copy link##github') then pcall(ac.setClipboardText, c.github) end
  hint('Newest version first, issues, and contributions: open an issue before a pull request.')
end

-- What is set once and forgotten, and what only matters when something looks wrong
local function tabSetup()
  offY(4)
  toggle('hideReplay', 'Hide the line in replays')
  toggle('hideGameLine', "Turn off the game's ideal line")
  toggle('soloOnly', 'Learn speed only when alone on track')
  if ui.checkbox('Fastest line for this car', S.optimal) then
    S.optimal = not S.optimal
    if S.optimal then
      if opt.line then finishTrack(opt.line) elseif not opt.running then startOptimizer() end
    else
      finishTrack(nil)
    end
  end
  tip("Off: the line the track's AI drives.")
  if S.optimal and opt.line and opt.hasSides and not opt.running then
    if ui.button('Recompute the line') then startOptimizer(true) end
    tip('Makes the line again from zero, without what it took from your driving. The speeds learned stay.')
  end
  offY(4)
  section('Car: margins and grip', false, tuning)
  section('Wet road', false, wet)
  section('Diagnostics', false, diagnostics)
end

local TABS = {
  { 'Drive', tabDrive },
  { 'Look', tabLook },
  { 'Laps', tabLaps },
  { 'Setup', tabSetup },
  { 'About', tabAbout },
}

-- Compact window: just the brake call and the bar
local function hudWindow()
  if not St.ready then
    hint(St.err and 'CarLine: error' or 'Loading...')
    return
  end
  ui.pushFont(ui.Font.Huge)
  ui.textColored(St.hudText, St.hudColor)
  ui.popFont()
  pcall(drawBrakeBar)
  if St.nextCornerKmh then
    ui.textColored(string.format('%.0f km/h in %.0f m', St.nextCornerKmh, St.nextCornerDist), C.grey)
  end
  -- the settings are in the other window, and the HUD is the one most people have open: say so until they open it once
  if not S.configSeen then hint('Settings: enable "CarLine" in the apps bar') end
end

local function mainWindow()
  S.configSeen = true       -- this function only runs while the window is open
  if St.err then
    ui.textColored('Error: ' .. St.err, C.red)
    hint('Details in carline.log, in the app folder.')
    return
  end
  if not St.ready then
    ui.text('Loading racing line...')
    return
  end

  hud()
  if Log.lastError then
    ui.textColored('Error: ' .. Log.lastError, C.red)
    hint('Details in carline.log, in the app folder.')
  end
  offY(6)

  if ui.tabBar and ui.tabItem then
    ui.tabBar('##carLineTabs', function()
      for _, t in ipairs(TABS) do
        ui.tabItem(t[1], t[2])
      end
    end)
  else
    for i, t in ipairs(TABS) do
      if i > 1 then ui.sameLine() end
      if ui.button((S.tab == i and '> ' or '') .. t[1]) then S.tab = i end
    end
    ui.separator()
    if not TABS[S.tab] then S.tab = 1 end
    TABS[S.tab][2]()
  end
end

return { hudWindow = hudWindow, mainWindow = mainWindow }
