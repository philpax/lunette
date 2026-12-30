-- Decides whether a value is plain data: nil, booleans, numbers, strings, vectors, and tables without metatables or
-- cycles whose keys are strings or finite numbers. Plain data serialises without loss.

local plain = {}

local SCALARS: { [string]: boolean } = { ['nil'] = true, boolean = true, number = true, string = true, vector = true }

local function describe(path: { string | number }): string
  local text = ''
  for _, key in path do
    text ..= if type(key) == 'number' then '[' .. tostring(key) .. ']' else '.' .. key
  end
  return if text == '' then 'the value' else 'the value at ' .. text
end

local function walk(value: unknown, path: { string | number }, active: { [unknown]: boolean }): string?
  local kind = typeof(value)
  if SCALARS[kind] then
    return nil
  elseif kind ~= 'table' then
    return describe(path) .. ' is a ' .. kind
  end
  local raw = value :: { [unknown]: unknown }
  if getmetatable(raw) ~= nil then
    return describe(path) .. ' has a metatable'
  end
  if active[raw] then
    return describe(path) .. ' contains itself'
  end
  active[raw] = true
  for key, child in raw do
    if type(key) == 'number' then
      if key ~= key or math.abs(key) == math.huge then
        return describe(path) .. ' has a key that is not finite'
      end
    elseif type(key) ~= 'string' then
      return describe(path) .. ' has a ' .. typeof(key) .. ' key'
    end
    table.insert(path, key :: string | number)
    local problem = walk(child, path, active)
    table.remove(path)
    if problem then
      return problem
    end
  end
  active[raw] = nil
  return nil
end

-- Answers nil for plain data, or why the value is not plain data.
function plain.problem(value: unknown): string?
  return walk(value, {}, {})
end

return plain
