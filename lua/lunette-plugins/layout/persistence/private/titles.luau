-- Decides whether a title tells one window of an application from the others, and reduces such a title to a fingerprint.
-- The saved arrangement holds fingerprints because a title can name a private page or document.

local titles = {}

local SEPARATORS: { string } = { ' - ', ' — ', ' – ', ' | ', ' · ' }

-- The letters and digits of a text, so that `google-chrome` and `Google Chrome` compare equal. Bytes past ASCII stay.
local function bare(text: string): string
  return (string.gsub(string.lower(text), '[^%w\128-\255]', ''))
end

-- The names in an application id, without the leading domain of a reverse-DNS id.
local function names(appId: string): { string }
  local parts: { string } = {}
  for part in string.gmatch(appId, '[^.]+') do
    table.insert(parts, bare(part))
  end
  if #parts > 1 then
    table.remove(parts, 1)
  end
  return parts
end

local function namesApplication(segment: string, appId: string): boolean
  local text = bare(segment)
  for _, name in names(appId) do
    if name ~= '' and string.find(text, name, 1, true) then
      return true
    end
  end
  return false
end

-- Splits a title at its first or its last separator.
local function split(title: string, last: boolean): (string?, string?)
  local from: number?, to = nil, 0
  for _, separator in SEPARATORS do
    local start = 1
    while true do
      local first, final = string.find(title, separator, start, true)
      if not first or not final then
        break
      end
      if from == nil or (last and first > from) or (not last and first < from) then
        from, to = first, final
      end
      if not last then
        break
      end
      start = first + 1
    end
  end
  if not from then
    return nil, nil
  end
  return string.sub(title, 1, from - 1), string.sub(title, to + 1)
end

-- A 32-bit FNV-1a hash. Its prime is 2^24 + 403, and multiplying by the parts apart keeps every step exact.
local function hash(text: string, seed: number): number
  local value = seed
  for index = 1, #text do
    value = bit32.bxor(value, string.byte(text, index))
    value = (value * 403 + bit32.lshift(value, 24)) % 2 ^ 32
  end
  return value
end

-- What the application shows in the window, without unread counts or a mark for unsaved changes. A count stands first or
-- at the end of a part, as in `Inbox (5) - Mail`. A number inside a part, as in `report (1).pdf`, is part of the name.
local function subject(text: string): string
  local plain = string.gsub(text .. SEPARATORS[1], '^%s*%(%d+%+?%)%s*', '')
  plain = string.gsub(plain, '^%s*[%*●•]+%s*', '')
  for _, separator in SEPARATORS do
    local literal = string.gsub(separator, '%p', '%%%0')
    plain = string.gsub(plain, '%s*%(%d+%+?%)(' .. literal .. ')', '%1')
  end
  plain = string.sub(plain, 1, -#SEPARATORS[1] - 1)
  plain = string.gsub(plain, '%s+', ' ')
  return (string.match(plain, '^%s*(.-)%s*$')) or ''
end

-- The fingerprint of a title that names the application beside something else, such as a page or a document. A title of
-- the application alone, a shell's directory, or a command is nil, because another window can have it as well.
function titles.fingerprint(title: string?, appId: string): string?
  if title == nil then
    return nil
  end
  local shown, application = split(title, true)
  if not shown or not application then
    return nil
  end
  if not namesApplication(application, appId) then
    local first, rest = split(title, false)
    if not first or not rest or not namesApplication(first, appId) then
      return nil
    end
    shown, application = rest, first
  end
  local text = subject(shown)
  if text == '' then
    return nil
  end
  -- An update changes the version in a title, and private windows name the application differently.
  local name = bare((string.gsub(application, '%s+v?%d[%d%.]*', '')))
  local whole = text .. '\0' .. name
  return string.format('%08x%08x', hash(whole, 2166136261), hash(whole, 84696351))
end

return titles
