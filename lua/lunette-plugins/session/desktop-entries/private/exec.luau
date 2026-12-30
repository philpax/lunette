-- Splits the Exec key of a desktop entry into a program and its arguments, by the Desktop Entry Specification's quoting
-- rules, with single quotes read as GLib reads them.

local exec = {}

-- The field codes that stand for files, icons, and other values that a launch without a document leaves out.
local EMPTY: { [string]: boolean } = {}
for code in string.gmatch('fFuUikdDnNvm', '.') do
  EMPTY[code] = true
end

-- An argument with its field codes replaced, nil for one that only stood for a value left out, and false for one with a
-- code that the specification does not define.
local function expand(argument: string, quoted: boolean, name: string): string | false | nil
  local valid = true
  local expanded = string.gsub(argument, '%%(.?)', function(code: string): string
    if code == '%' then
      return '%'
    elseif code == 'c' then
      return name
    end
    valid = valid and EMPTY[code] == true
    return ''
  end)
  if not valid then
    return false
  end
  return if expanded == '' and argument ~= '' and not quoted then nil else expanded
end

-- The command, or nil when the key is malformed or names no program. `name` is the application's.
function exec.split(value: string, name: string): { string }?
  local result: { string } = {}
  local current: { string }? = nil
  local quote: string? = nil
  local quoted = false
  local function finish(): boolean
    local characters = current
    if characters then
      local argument = expand(table.concat(characters), quoted, name)
      if argument == false then
        return false
      elseif argument then
        table.insert(result, argument)
      end
    end
    current, quoted = nil, false
    return true
  end
  local index = 1
  while index <= #value do
    local character = string.sub(value, index, index)
    if quote then
      if character == quote then
        quote = nil
      elseif quote == '"' and character == '\\' and string.find(value, '^["`$\\]', index + 1) then
        index += 1
        table.insert(current :: { string }, string.sub(value, index, index))
      else
        table.insert(current :: { string }, character)
      end
    elseif string.find(character, '%s') then
      if not finish() then
        return nil
      end
    else
      local characters: { string } = current or {}
      current = characters
      if character == '"' or character == "'" then
        quote, quoted = character, true
      elseif character == '\\' and index < #value then
        index += 1
        table.insert(characters, string.sub(value, index, index))
      else
        table.insert(characters, character)
      end
    end
    index += 1
  end
  if quote or not finish() or #result == 0 or result[1] == '' then
    return nil
  end
  return result
end

return exec
