-- ui/core: the building blocks of the CarLine window: layout helpers, widgets, the HUD, the map and the corners table.
-- Reads the shared state from cl_state (St); the calls into the rest of the app come in as hooks.
local Cfg = require('cl_cfg')
local St = require('cl_state')
local S, C = Cfg.S, Cfg.C
local VT, GM, ZONE, MX, MZ = St.VT, St.GM, St.ZONE, St.MX, St.MZ
local idx, fwdSteps = St.idx, St.fwdSteps
-- functions that still live in CarLine.lua, registered by it before this module loads (St.hooks)
local buildShapes, buildPalette, buildGeometry, recomputeAll, brakeShift, cornerGain, totalGain, aiVirtualTime, readSides = St.hooks.buildShapes, St.hooks.buildPalette, St.hooks.buildGeometry, St.hooks.recomputeAll, St.hooks.brakeShift, St.hooks.cornerGain, St.hooks.totalGain, St.hooks.aiVirtualTime, St.hooks.readSides
local ROWS_PER_PAGE = 8

local function offY(y) if ui.offsetCursorY then ui.offsetCursorY(y) end end

local function availW()
  local ok, w = pcall(ui.availableSpaceX)
  if ok and type(w) == 'number' and w > 50 then return w end
  return 360
end

local function header(text)
  offY(4)
  ui.textColored(text, C.title)
  ui.separator()
end

local function hint(text) ui.textColored(text, C.dim) end

-- Collapsible section (a plain header when the tree widget isn't there)
local function section(title, open, fn)
  if not ui.treeNode then header(title) fn() return end
  if open and ui.TreeNodeFlags and ui.TreeNodeFlags.DefaultOpen then
    ui.treeNode(title, ui.TreeNodeFlags.DefaultOpen, fn)
  else
    ui.treeNode(title, fn)
  end
end

-- Tooltip for the widget just drawn (skipped when the build has no tooltips)
local function tip(text)
  if text and ui.itemHovered and ui.setTooltip and ui.itemHovered() then ui.setTooltip(text) end
end

local function slider(key, label, min, max, fmt, rebuild, help)
  if ui.setNextItemWidth then ui.setNextItemWidth(availW()) end
  local val, changed = ui.slider('##' .. key, S[key], min, max, label .. ': ' .. fmt)
  tip(help)
  if changed then
    S[key] = val
    if St.ready then
      if rebuild == 'profile' then recomputeAll()
      elseif rebuild == 'geometry' then buildGeometry()
      elseif rebuild == 'palette' then buildPalette()
      elseif rebuild == 'shapes' then buildShapes()
      elseif rebuild == 'sides' then readSides() end
    end
  end
end

local function toggle(key, label, help)
  if ui.checkbox(label, S[key]) then S[key] = not S[key] end
  tip(help)
end

-- What each thing on the road means (Drive tab, top)
local function guide()
  hint('Line colour')
  ui.textColored('Green', C.green) ui.sameLine() ui.text('you have margin: keep going')
  ui.textColored('Yellow / orange', C.yellow) ui.sameLine() ui.text('a braking zone is coming')
  ui.textColored('Red', C.red) ui.sameLine() ui.text('brake once the red reaches your car')
  offY(4)
  hint('Circle on the road (brake marker)')
  ui.textWrapped('It sits at the brake point. It fades as the braking still needed gets smaller: ' ..
    'ease off the brake with it (trail braking) and let go when it is gone.')
  offY(4)
  hint('Number in the circle')
  ui.textWrapped('The gear to be in for the corner it leads to. Only the nearest corner has one; ' ..
    'Look > Brake marker sets how many, and how big.')
end

local function multColor(m)
  if m > 1.005 then return C.green
  elseif m < 0.995 then return C.orange end
  return C.grey
end

-- Brake distance bar (fills up as the brake point gets closer)
local function drawBrakeBar()
  local w, h = availW(), 8
  local p = ui.getCursor()
  local frac = 0
  if St.brakeIn then frac = 1 - math.min(1, St.brakeIn / 300) end
  ui.drawRectFilled(p, vec2(p.x + w, p.y + h), rgbm(1, 1, 1, 0.08), 3)
  if frac > 0 then
    ui.drawRectFilled(p, vec2(p.x + w * frac, p.y + h), St.hudColor, 3)
  end
  ui.dummy(vec2(w, h))
end

local function hud()
  ui.pushFont(ui.Font.Huge)
  ui.textColored(St.hudText, St.hudColor)
  ui.popFont()
  pcall(drawBrakeBar)
  offY(2)
  if St.nextCornerKmh then
    ui.text(string.format('Next corner  %.0f km/h  in %.0f m', St.nextCornerKmh, St.nextCornerDist))
  else
    ui.textColored('No slow corner in the next 800 m', C.dim)
  end
  ui.textColored(string.format('Speed  %.0f km/h', St.v * 3.6), C.grey)
  if St.learnMsg ~= '' and os.clock() - St.learnMsgTime < 8 then
    ui.textColored(St.learnMsg, C.info)
  end
end

-- Label layout: start each label on the outside of its corner (perpendicular to
-- the track), then nudge labels apart until they don't overlap each other or the
-- track. Cached until the map size or corner list changes.
local function buildMapLayout(w, h)
  local pad = 18
  local sx = math.max(1, St.mapMaxX - St.mapMinX)
  local sz = math.max(1, St.mapMaxZ - St.mapMinZ)
  local scale = math.min((w - pad * 2) / sx, (h - pad * 2) / sz)
  local ox = (w - sx * scale) / 2
  local oy = (h - sz * scale) / 2
  -- both axes flipped (x too, not only z): the game's own map has z pointing down, so flipping only z drew the
  -- track as a mirror image of it
  local function pr(i) return ox + (St.mapMaxX - MX[i]) * scale, oy + (St.mapMaxZ - MZ[i]) * scale end

  local stride = math.max(3, math.floor(St.N / 450))
  local TS = {}
  for i = 1, St.N, stride do
    local x, y = pr(i)
    TS[#TS + 1] = { x, y }
  end

  local labs = {}
  for _, c in ipairs(St.CORN) do
    local px, py = pr(c.m)
    local ax, ay = pr(idx(c.m - 5))
    local bx, by = pr(idx(c.m + 5))
    local tx, ty = bx - ax, by - ay
    local tl = math.max(1e-3, math.sqrt(tx * tx + ty * ty))
    local nx, ny = -ty / tl, tx / tl
    -- pick the side of the track with less stuff around
    local best, bestCount = 1, 1e9
    for _, s in ipairs({ 1, -1 }) do
      local qx, qy = px + nx * s * 18, py + ny * s * 18
      local cnt = 0
      for _, t in ipairs(TS) do
        if math.abs(t[1] - qx) < 16 and math.abs(t[2] - qy) < 10 then cnt = cnt + 1 end
      end
      if cnt < bestCount then best, bestCount = s, cnt end
    end
    local label = 'C' .. c.id
    labs[#labs + 1] = {
      c = c, label = label, px = px, py = py,
      x = px + nx * best * 18, y = py + ny * best * 18,
      w = 7 * #label + 4, h = 13,
    }
  end

  local function sgn(v) return v >= 0 and 1 or -1 end
  for _ = 1, 90 do
    for i, a in ipairs(labs) do
      local fx, fy = 0, 0
      for j, b in ipairs(labs) do
        if i ~= j then
          local dx, dy = a.x - b.x, a.y - b.y
          local ovx = (a.w + b.w) / 2 + 3 - math.abs(dx)
          local ovy = (a.h + b.h) / 2 + 2 - math.abs(dy)
          if ovx > 0 and ovy > 0 then
            if ovx < ovy then fx = fx + sgn(dx) * ovx * 0.5 else fy = fy + sgn(dy) * ovy * 0.5 end
          end
        end
        -- keep off every corner dot
        local ddx, ddy = a.x - b.px, a.y - b.py
        if math.abs(ddx) < a.w / 2 + 4 and math.abs(ddy) < a.h / 2 + 4 then
          fx, fy = fx + sgn(ddx) * 1.2, fy + sgn(ddy) * 1.2
        end
      end
      for _, t in ipairs(TS) do
        local dx, dy = a.x - t[1], a.y - t[2]
        if math.abs(dx) < a.w / 2 + 3 and math.abs(dy) < a.h / 2 + 3 then
          fx, fy = fx + sgn(dx) * 0.8, fy + sgn(dy) * 0.8
        end
      end
      -- don't drift too far from its corner
      local dx, dy = a.px - a.x, a.py - a.y
      local d = math.sqrt(dx * dx + dy * dy)
      if d > 34 then fx, fy = fx + dx / d * (d - 34) * 0.15, fy + dy / d * (d - 34) * 0.15 end
      a.x = math.min(w - a.w / 2 - 2, math.max(a.w / 2 + 2, a.x + fx))
      a.y = math.min(h - a.h / 2 - 2, math.max(a.h / 2 + 2, a.y + fy))
    end
  end

  return { w = w, h = h, n = #St.CORN, pr = pr, labs = labs }
end

local function drawMap(w, h)
  local origin = ui.getCursor()
  if not St.mapLayout or St.mapLayout.w ~= w or St.mapLayout.h ~= h or St.mapLayout.n ~= #St.CORN then
    St.mapLayout = buildMapLayout(w, h)
  end
  local L = St.mapLayout
  local ox, oy = origin.x, origin.y
  local function proj(i)
    local x, y = L.pr(i)
    return vec2(ox + x, oy + y)
  end
  ui.drawRectFilled(origin, vec2(ox + w, oy + h), rgbm(0, 0, 0, 0.18), 6)

  local stride = 6
  local prev = proj(1)
  for i = 1 + stride, St.N + stride, stride do
    local j = idx(i)
    local cur = proj(j)
    ui.drawLine(prev, cur, multColor(GM[j] or 1), 3)
    prev = cur
  end

  for _, a in ipairs(L.labs) do
    local c = a.c
    local active = St.pass and St.pass.c == c
    local col = active and rgbm(1, 1, 0.5, 1) or multColor(c.mult)
    local p = vec2(ox + a.px, oy + a.py)
    -- leader line to the nearest edge of the label box
    local ex = math.max(a.x - a.w / 2, math.min(a.px, a.x + a.w / 2))
    local ey = math.max(a.y - a.h / 2, math.min(a.py, a.y + a.h / 2))
    ui.drawLine(p, vec2(ox + ex, oy + ey), rgbm(col.r, col.g, col.b, 0.5), 1)
    ui.drawCircleFilled(p, active and 4 or 2.5, col)
    ui.setCursor(vec2(ox + a.x - a.w / 2 + 2, oy + a.y - a.h / 2 - 1))
    ui.textColored(a.label, col)
  end

  ui.drawCircleFilled(proj(St.ci), 5, rgbm(1, 1, 1, 1))
  ui.setCursor(origin)
  ui.dummy(vec2(w, h))
end

local LAST_COLOR = {
  ['faster'] = C.green, ['at limit'] = C.green, ['clean'] = C.grey,
  ['spin'] = C.red, ['off track'] = C.red,
}

-- The corner you are in, or the next one ahead
local function focusCorner()
  local z = ZONE[St.ci]
  if z then return St.CORN[z] end
  local best, bd = nil, 1e9
  for _, c in ipairs(St.CORN) do
    local d = fwdSteps(St.ci, c.m)
    if d < bd then best, bd = c, d end
  end
  return best
end

local manualPageTime = -100   -- after pressing < or >, auto paging waits a bit

local function cornersTable()
  if #St.CORN == 0 then
    hint('No corners detected yet.')
    return
  end
  local pages = math.max(1, math.ceil(#St.CORN / ROWS_PER_PAGE))
  -- follow the car: show the page of the corner you're in / approaching
  if os.clock() - manualPageTime > 10 then
    local fc = focusCorner()
    if fc then S.page = math.ceil(fc.id / ROWS_PER_PAGE) end
  end
  if S.page > pages then S.page = pages end
  if S.page < 1 then S.page = 1 end
  local gain, timedN = totalGain()
  if timedN > 0 then
    local gs = math.abs(gain) < 0.005 and '0.00' or string.format('%s%.2f', gain >= 0 and '-' or '+', math.abs(gain))
    ui.textColored(string.format('Learning gain: %s s per lap  (%d corners timed)', gs, timedN),
      gain >= 0 and C.green or C.orange)
  else
    hint('Lap time gain shows up after your first clean passes.')
  end
  ui.pushFont(ui.Font.Monospace)
  ui.textColored('Corner Target Grip  Brake  Best    Gain toAI  Clean Last', C.title)
  local from = (S.page - 1) * ROWS_PER_PAGE + 1
  local shown = 0
  for i = from, math.min(#St.CORN, from + ROWS_PER_PAGE - 1) do
    local c = St.CORN[i]
    local g = cornerGain(c)
    local bestS = c.bestT > 0 and string.format('%5.2fs', c.bestT) or '   -  '
    local gainS = g and (math.abs(g) < 0.005 and ' 0.00' or string.format('%+5.2f', -g)) or '   - '
    local function r0(x) local y = math.floor(x + 0.5) if y == 0 then return 0 end return y end
    local lineS
    if c.useOwn then
      lineS = 'YOU'
    elseif c.bestT > 0 then
      lineS = string.format('%+.2f', c.bestT - aiVirtualTime(c))
    else
      lineS = 'AI'
    end
    local line = string.format('C%-4d %4.0f  %+4d%% %+4dm  %s %s %-5s %2d/%-2d ',
      c.id, VT[c.m] * 3.6, r0((c.mult - 1) * 100), r0(brakeShift(c)), bestS, gainS,
      lineS, c.clean, c.passes)
    local active = St.pass and St.pass.c == c
    ui.textColored(line, active and rgbm(1, 1, 0.5, 1) or multColor(c.mult))
    ui.sameLine(0, 0)
    ui.textColored(c.last or '', LAST_COLOR[c.last or ''] or C.grey)
    shown = shown + 1
  end
  for _ = shown + 1, ROWS_PER_PAGE do ui.text(' ') end   -- keep the height fixed
  ui.popFont()
  offY(2)
  if ui.button('  <  ') and S.page > 1 then S.page = S.page - 1 manualPageTime = os.clock() end
  ui.sameLine()
  ui.text(string.format('Page %d / %d', S.page, pages))
  ui.sameLine()
  if ui.button('  >  ') and S.page < pages then S.page = S.page + 1 manualPageTime = os.clock() end
  hint('Brake: metres later (+) / earlier (-) than untrained.')
end

return {
  offY = offY,
  availW = availW,
  header = header,
  hint = hint,
  section = section,
  slider = slider,
  toggle = toggle,
  tip = tip,
  guide = guide,
  drawBrakeBar = drawBrakeBar,
  hud = hud,
  drawMap = drawMap,
  cornersTable = cornersTable,
}
