-- What decides where the host's desktop entries are and which of them to show. Lua cannot read the environment, so a
-- shell prints the few variables that matter, one to a line.
local entry = require './entry'

local environment = {}

export type Environment = { read directories: { string }, read preferences: entry.Preferences }

local VARIABLES: { string } =
  { 'HOME', 'XDG_DATA_HOME', 'XDG_DATA_DIRS', 'LC_ALL', 'LC_MESSAGES', 'LANG', 'XDG_CURRENT_DESKTOP' }

local quoted: { string } = {}
for index, name in VARIABLES do
  quoted[index] = `"${name}"`
end

environment.COMMAND = table.freeze { 'sh', '-c', `printf '%s\\n' {table.concat(quoted, ' ')}` } :: { string }

local function absolute(list: { string }): { string }
  local result: { string } = {}
  for _, path in list do
    local trimmed = string.match(path, '^(/.-)/*$')
    if trimmed and not table.find(result, trimmed) then
      table.insert(result, trimmed)
    end
  end
  return result
end

-- The environment that the command printed, or nil while lines are missing.
function environment.read(output: string): Environment?
  local lines = string.split(output, '\n')
  if #lines <= #VARIABLES then
    return nil
  end
  local values: { [string]: string } = {}
  for index, name in VARIABLES do
    values[name] = lines[index]
  end
  local function first(...: string): string
    for _, name in { ... } do
      if values[name] ~= '' then
        return values[name]
      end
    end
    return ''
  end
  local own, shared = first 'XDG_DATA_HOME', first 'XDG_DATA_DIRS'
  if own == '' then
    own = values.HOME .. '/.local/share'
  end
  if shared == '' then
    shared = '/usr/local/share:/usr/share'
  end
  return {
    directories = absolute { own, table.unpack(string.split(shared, ':')) },
    preferences = {
      locales = entry.locales(first('LC_ALL', 'LC_MESSAGES', 'LANG')),
      desktops = string.split(values.XDG_CURRENT_DESKTOP, ':'),
    },
  }
end

return environment
