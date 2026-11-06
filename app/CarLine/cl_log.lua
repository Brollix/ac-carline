-- Log: carline.log in the app folder (last 300 lines, kept between sessions). Each distinct error is written
-- once, not every frame. Errors that stop the app from loading at all happen before this runs: those are only
-- in Documents\Assetto Corsa\logs\custom_shaders_patch.log (logs.bat shows CarLine's lines from both).
local Log = { lines = nil, seen = {}, lastError = nil }
function Log.write(kind, text)
  text = tostring(text)
  local key = kind .. '|' .. text
  if Log.seen[key] then return end
  Log.seen[key] = true
  local okDir, dir = pcall(function() return __dirname end)
  local path = (okDir and type(dir) == 'string') and (dir .. '/carline.log') or nil
  if not Log.lines then
    Log.lines = {}
    local okL, old = pcall(function() return path and io.load(path) end)
    if okL and type(old) == 'string' then
      for l in old:gmatch('[^\r\n]+') do Log.lines[#Log.lines + 1] = l end
    end
  end
  local okT, stamp = pcall(os.date, '%Y-%m-%d %H:%M:%S')
  local line = (okT and stamp or '?') .. ' [' .. kind .. '] ' .. text:gsub('\r?\n', '\n    ')
  Log.lines[#Log.lines + 1] = line
  while #Log.lines > 300 do table.remove(Log.lines, 1) end
  if kind == 'error' then Log.lastError = text:match('^[^\n]*') end
  if path then pcall(io.save, path, table.concat(Log.lines, '\n') .. '\n') end
end
-- Runs fn and logs any error with its stack trace
function Log.guard(where, fn, ...)
  local ok, err = xpcall(fn, function(e) return debug and debug.traceback(tostring(e), 2) or tostring(e) end, ...)
  if not ok then Log.write('error', where .. ': ' .. tostring(err)) end
  return ok
end

return Log
