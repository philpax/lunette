-- Reads one freedesktop desktop entry as an application that a launcher lists.
local applications = require '@lunette-contracts/applications'
local exec = require './exec'

local entry = {}

export type Preferences = {
  -- The suffixes of localised keys to try, the best first.
  read locales: { read [number]: string },
  -- The names of the desktop that the session runs on, which an entry can ask for or refuse.
  read desktops: { read [number]: string },
}

local ESCAPES: { [string]: string } = { s = ' ', n = '\n', t = '\t', r = '\r', ['\\'] = '\\' }

local function unescape(value: string): string
  return (
    string.gsub(value, '\\(.)', function(character: string): string
      return ESCAPES[character] or '\\' .. character
    end)
  )
end

local function split(value: string?, separator: string): { string }
  local result: { string } = {}
  for _, part in string.split(value or '', separator) do
    if part ~= '' then
      table.insert(result, part)
    end
  end
  return result
end

-- The keys of the entry's main group. Other groups hold the entry's extra actions.
local function keysOf(text: string): { [string]: string }
  local keys: { [string]: string } = {}
  local main = false
  for line in string.gmatch(text, '[^\r\n]+') do
    local group = string.match(line, '^%[(.*)%]%s*$')
    if group then
      main = group == 'Desktop Entry'
    elseif main then
      local key, value = string.match(line, '^([^=%s]+)%s*=%s*(.-)%s*$')
      if key and value and keys[key] == nil then
        keys[key] = value
      end
    end
  end
  return keys
end

local function names(list: { string }, desktops: { read [number]: string }): boolean
  for _, desktop in desktops do
    if table.find(list, desktop) then
      return true
    end
  end
  return false
end

-- The locale suffixes for a value of LANG or its like, such as `en_AU.UTF-8`.
function entry.locales(value: string): { string }
  local plain, modifier = string.match(value, '^([^@]*)@?(.*)$')
  local place = string.match(plain or '', '^[^.]*') or ''
  local language, country = string.match(place, '^(%a+)_?(%w*)$')
  if not language or language == 'C' or language == 'POSIX' then
    return {}
  end
  local result: { string } = {}
  local marked = modifier ~= nil and modifier ~= ''
  if country and country ~= '' then
    if marked then
      table.insert(result, `{language}_{country}@{modifier}`)
    end
    table.insert(result, `{language}_{country}`)
  end
  if marked then
    table.insert(result, `{language}@{modifier}`)
  end
  table.insert(result, language)
  return result
end

-- The application, or nil for an entry that is not one, that hides itself, or that is malformed.
function entry.parse(id: string, text: string, preferences: Preferences): applications.Application?
  local keys = keysOf(text)
  if keys.Type ~= 'Application' or keys.NoDisplay == 'true' or keys.Hidden == 'true' then
    return nil
  end
  local only = keys.OnlyShowIn
  if
    (only and not names(split(only, ';'), preferences.desktops))
    or names(split(keys.NotShowIn, ';'), preferences.desktops)
  then
    return nil
  end
  local name: string? = keys.Name
  for _, locale in preferences.locales do
    local localised = keys[`Name[{locale}]`]
    if localised then
      name = localised
      break
    end
  end
  local command: string? = keys.Exec
  if not name or not command or name == '' or not utf8.len(name) then
    return nil
  end
  local shown = unescape(name)
  local argv = exec.split(unescape(command), shown)
  if not argv then
    return nil
  end
  local directory: string? = keys.Path
  return table.freeze {
    id = id,
    name = shown,
    argv = table.freeze(argv),
    categories = table.freeze(split(keys.Categories, ';')),
    terminal = keys.Terminal == 'true',
    directory = if directory and directory ~= '' then unescape(directory) else nil,
  }
end

return entry
