-- Runs app\CarLine\carmodel.lua outside the game (MoonSharp, from CarModelTester.exe).
-- Emulates the bits of CSP the model uses: ac.INIConfig:get / :tryGetLut and ac.DataLUT11:get / :bounds.

local function trim(s) return (s:gsub('^%s+', ''):gsub('%s+$', '')) end

function parseLut(text)
  local pts = {}
  if not text then return nil end
  if text:sub(1, 1) == '(' then
    for x, y in text:gmatch('([%-%d%.eE]+)%s*=%s*([%-%d%.eE]+)') do pts[#pts + 1] = { tonumber(x), tonumber(y) } end
  else
    for line in text:gmatch('[^\r\n]+') do
      line = line:gsub(';.*', '')
      local x, y = line:match('^%s*([%-%d%.eE]+)%s*|%s*([%-%d%.eE]+)')
      if x then pts[#pts + 1] = { tonumber(x), tonumber(y) } end
    end
  end
  if #pts == 0 then return nil end
  table.sort(pts, function(a, b) return a[1] < b[1] end)
  local lut = {}
  function lut:get(x)
    if x <= pts[1][1] then return pts[1][2] end
    for i = 2, #pts do
      if x <= pts[i][1] then
        local a, b = pts[i - 1], pts[i]
        if b[1] == a[1] then return b[2] end
        return a[2] + (b[2] - a[2]) * (x - a[1]) / (b[1] - a[1])
      end
    end
    return pts[#pts][2]
  end
  function lut:getPointInput(i)
    local p = pts[i + 1]
    return p and p[1] or (0 / 0)
  end
  function lut:bounds()
    local minY, maxY = math.huge, -math.huge
    for _, p in ipairs(pts) do minY, maxY = math.min(minY, p[2]), math.max(maxY, p[2]) end
    return { x = pts[1][1], y = minY }, { x = pts[#pts][1], y = maxY }
  end
  return lut
end

function parseIni(text, readFile)
  if not text then return nil end
  local sections, cur = {}, nil
  for line in text:gmatch('[^\r\n]+') do
    line = trim(line:gsub(';.*', ''))
    local name = line:match('^%[(.-)%]')
    if name then
      cur = {}
      sections[trim(name)] = cur
    elseif cur then
      local k, v = line:match('^([^=]+)=(.*)$')
      if k then
        local vals = {}
        for part in v:gmatch('[^,]+') do vals[#vals + 1] = trim(part) end
        if #vals == 0 then vals[1] = '' end
        cur[trim(k)] = vals
      end
    end
  end
  local ini = { sections = sections }
  function ini:get(section, key, default)
    local s = sections[section]
    local v = s and s[key]
    if not v then return default end
    if default == nil then return v end
    if type(default) == 'number' then return tonumber(v[1]) or default end
    return v[1]
  end
  function ini:tryGetLut(section, key)
    local s = sections[section]
    local v = s and s[key]
    if not v or v[1] == '' then return nil end
    local raw = table.concat(v, ',')
    if raw:sub(1, 1) == '(' then return parseLut(raw) end
    return parseLut(readFile(raw))
  end
  return ini
end

local M = dofile(__appDir .. '/carmodel.lua')

-- Speed where lateral grip covers a corner of radius r (same search as the app)
local function cornerKmh(model, r)
  local lo, hi = 0, 420 / 3.6
  for _ = 1, 30 do
    local mid = (lo + hi) * 0.5
    if model.lat(mid) >= mid * mid / r then lo = mid else hi = mid end
  end
  return lo * 3.6
end

-- Text dump of a car's model for tools\ref (Python reference optimizer): one line of info, then the
-- lateral / braking / acceleration limits (m/s^2) at 0, 1, 2... m/s, exactly what lineopt.lua gets.
function exportCar(carId)
  local function readFile(name) return __readCarData(carId, name) end
  local src = {
    ini = function(name) return parseIni(readFile(name), readFile) end,
    lut = function(name) return parseLut(readFile(name)) end,
  }
  local model, err = M.build(src, {})
  if not model then return nil, err end
  local out = { string.format('car %s mass %.1f compound %s halfWidth %.3f vTop %.2f', carId, model.info.mass,
    tostring(model.info.compound):gsub('%s', '_'), model.info.halfWidth, model.vTop) }
  for i = 0, math.floor(420 / 3.6) + 1 do
    out[#out + 1] = string.format('%d %.5f %.5f %.5f', i, model.lat(i), model.brake(i), model.accel(i))
  end
  return table.concat(out, '\n')
end

local printedHeader = false
function runCar(carId)
  local function readFile(name) return __readCarData(carId, name) end
  local src = {
    ini = function(name) return parseIni(readFile(name), readFile) end,
    lut = function(name) return parseLut(readFile(name)) end,
  }
  if not printedHeader then
    printedHeader = true
    print(string.format('%-34s %-14s %5s %4s %4s %5s %5s %4s | %-29s | %-9s | %4s %s',
      'car', 'compound', 'kg', 'muF', 'muR', 'ClA', 'CdA', 'cg', 'lateral g  80/120/160/200/250', 'brake g', 'top', 'abs') .. '  corner km/h R30/R100/R300')
  end
  local ok, model, err = pcall(M.build, src, {})
  if not ok then
    print(string.format('%-34s ERROR %s', carId, tostring(model)))
    return
  end
  if not model then
    print(string.format('%-34s -- %s', carId, tostring(err)))
    return
  end
  local i = model.info
  local function lg(kmh) return model.lat(kmh / 3.6) / 9.81 end
  local function bg(kmh) return model.brake(kmh / 3.6) / 9.81 end
  print(string.format('%-34s %-14s %5.0f %4.2f %4.2f %5.2f %5.2f %4.2f | %4.2f %4.2f %4.2f %4.2f %4.2f | %4.2f %4.2f | %4.0f %s',
    carId:sub(1, 34), tostring(i.compound):sub(1, 14), i.mass, i.muF, i.muR, i.claF + i.claR, i.cda, i.cg,
    lg(80), lg(120), lg(160), lg(200), lg(250), bg(100), bg(200), model.vTop * 3.6, i.abs and 'yes' or 'no') .. string.format('  %3.0f %3.0f %3.0f', cornerKmh(model, 30), cornerKmh(model, 100), cornerKmh(model, 300)))
end
