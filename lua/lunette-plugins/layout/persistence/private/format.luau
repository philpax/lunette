-- Reads and writes versioned arrangement files. File chunks run in an empty environment. Version 4 and later poses are
-- relative to the workspace frame; earlier poses are in runtime space, and the default frame, which is the identity,
-- migrates them unchanged. Version 5 separates general tags from the tags that still need workspace migration. Version 6
-- adds what recognises a window that its application opens again.

local vocabulary = require '@lunette-contracts/vocabulary'

local format = {}

export type Entry = {
  kind: 'window' | 'monitor',
  key: string,
  slot: number,
  pose: string,
  width: number?,
  height: number?,
  -- The content size in logical pixels and the logical pixels per metre across, which version 4 writes beside the
  -- size in metres for a window panel at a density, all three or none. Restore asks the window's client for the content
  -- size, and the density determines the size in metres.
  contentWidth: number?,
  contentHeight: number?,
  density: number?,
  tags: { string },
  -- The fingerprint of a window's title, while the window is open or its application can still open it again, and the
  -- workspace property that the window had. Absent for a title that does not tell the window apart.
  title: string?,
  workspace: string?,
  -- The original tags of an entry that still needs workspace migration. An empty list marks an untagged legacy panel.
  legacyTags: { string }?,
  -- A version 1 or 2 input lock, read only to migrate it into the properties store. Never written.
  locked: boolean?,
}
export type File = { read entries: { Entry } }
export type Loaded =
  { read kind: 'arrangement', read version: number, read file: File, read skipped: { string } }
  | { read kind: 'fromTheFuture', read found: number }
  | { read kind: 'broken', read message: string }

local quote: (string | number) -> string
local renderEntry: (Entry) -> string
local readEntry: (any, number) -> (Entry?, string?)

format.VERSION = 6

local function isList(list: { [any]: any }): boolean
  local length, count = #list, 0
  for key in list do
    if type(key) ~= 'number' or key < 1 or key > length or key ~= math.floor(key) then
      return false
    end
    count += 1
  end
  return count == length
end

-- Malformed entries are refused and named in `skipped`; the rest load.
function format.read(text: string): Loaded
  local ok, chunk, failure = pcall(loadstring, text, '@arrangement')
  if not ok or not chunk then
    return { kind = 'broken', message = tostring(if ok then failure else chunk) }
  end
  -- File contents are untrusted even when this process wrote them.
  setfenv(chunk, {})

  local ran, held = pcall(chunk)
  if not ran then
    return { kind = 'broken', message = tostring(held) }
  end
  if type(held) ~= 'table' then
    return { kind = 'broken', message = 'the file holds a ' .. type(held) .. ', not an arrangement' }
  end

  local version = held.version
  if type(version) ~= 'number' or version ~= math.floor(version) or version < 1 then
    return { kind = 'broken', message = 'the file declares no version' }
  end
  if version > format.VERSION then
    return { kind = 'fromTheFuture', found = version }
  end
  if type(held.entries) ~= 'table' then
    return { kind = 'broken', message = 'the file holds no entry list' }
  end

  local entries: { Entry } = {}
  local skipped: { string } = {}
  if not isList(held.entries) then
    return { kind = 'broken', message = 'the file holds no dense entry list' }
  end
  for _, stored in ipairs(held.entries) do
    local entry, refused = readEntry(stored, version)
    if entry then
      entries[#entries + 1] = entry
    else
      skipped[#skipped + 1] = refused :: string
    end
  end
  return { kind = 'arrangement', version = version, file = { entries = entries }, skipped = skipped }
end

-- Whether any entry still holds tags from before workspaces, which a workspace provider has yet to migrate.
function format.pendingMigration(file: File): boolean
  for _, entry in file.entries do
    if entry.legacyTags then
      return true
    end
  end
  return false
end

function format.render(file: File): string
  local lines = {
    '-- The arrangement lunette last saved.',
    'return {',
    '  version = ' .. format.VERSION .. ',',
    '  entries = {',
  }
  for _, entry in ipairs(file.entries) do
    lines[#lines + 1] = renderEntry(entry)
  end
  lines[#lines + 1] = '  },'
  lines[#lines + 1] = '}'
  return table.concat(lines, '\n') .. '\n'
end

quote = function(value: string | number): string
  if type(value) == 'string' then
    return string.format('%q', value)
  end
  -- Seventeen significant digits preserve the exact double across restarts.
  return string.format('%.17g', value)
end

local function renderTags(names: { string }): string
  local quoted: { string } = {}
  for index, name in ipairs(names) do
    quoted[index] = quote(name)
  end
  return '{ ' .. table.concat(quoted, ', ') .. ' }'
end

-- Fixed field order keeps unchanged arrangements byte-for-byte stable. An absent size stays absent.
renderEntry = function(entry: Entry): string
  local fields = {
    'kind = ' .. quote(entry.kind),
    'key = ' .. quote(entry.key),
    'slot = ' .. quote(entry.slot),
    'pose = ' .. quote(entry.pose),
  }
  if entry.width then
    fields[#fields + 1] = 'width = ' .. quote(entry.width)
  end
  if entry.height then
    fields[#fields + 1] = 'height = ' .. quote(entry.height)
  end
  if entry.contentWidth then
    fields[#fields + 1] = 'contentWidth = ' .. quote(entry.contentWidth)
  end
  if entry.contentHeight then
    fields[#fields + 1] = 'contentHeight = ' .. quote(entry.contentHeight)
  end
  if entry.density then
    fields[#fields + 1] = 'density = ' .. quote(entry.density)
  end
  fields[#fields + 1] = 'tags = ' .. renderTags(entry.tags)
  if entry.title then
    fields[#fields + 1] = 'title = ' .. quote(entry.title)
  end
  if entry.workspace then
    fields[#fields + 1] = 'workspace = ' .. quote(entry.workspace)
  end
  if entry.legacyTags then
    fields[#fields + 1] = 'legacyTags = ' .. renderTags(entry.legacyTags)
  end
  return '    { ' .. table.concat(fields, ', ') .. ' },'
end

local function size(value: unknown): boolean
  return value == nil or (type(value) == 'number' and value > 0 and value < math.huge)
end

local function readTags(value: unknown, label: string): ({ string }?, string?)
  if type(value) ~= 'table' then
    return nil, 'has no ' .. label .. ' list'
  end
  local list = value :: { unknown }
  if not isList(list) then
    return nil, 'has no dense ' .. label .. ' list'
  end
  local tags: { string } = {}
  for index, name in ipairs(list) do
    if type(name) ~= 'string' then
      return nil, 'has a ' .. label .. ' ' .. index .. ' that is not a name'
    end
    tags[index] = name
  end
  return tags, nil
end

-- The parameter is `any` because narrowing `unknown` reaches `table` and no further.
readEntry = function(stored: any, version: number): (Entry?, string?)
  if type(stored) ~= 'table' then
    return nil, 'an entry is a table, not a ' .. type(stored)
  end
  local kind = stored.kind
  if kind ~= 'window' and kind ~= 'monitor' then
    return nil, 'an entry is over a window or a monitor, not a ' .. tostring(kind)
  end
  local key = stored.key
  if type(key) ~= 'string' or key == '' then
    return nil, 'an entry is keyed by a name, and ' .. tostring(key) .. ' is not one'
  end
  local function refuse(reason: string): (Entry?, string?)
    return nil, "the entry for '" .. key .. "' " .. reason
  end
  local slot = stored.slot
  if type(slot) ~= 'number' or slot < 1 or slot >= math.huge or slot ~= math.floor(slot) then
    return refuse 'has no slot'
  end
  if not vocabulary.decodePose(stored.pose) then
    return refuse 'carries no pose of sixteen numbers'
  end
  if not size(stored.width) or not size(stored.height) then
    return refuse 'has a size that is not a positive number'
  end
  local current = version >= 4
  if current and (not size(stored.contentWidth) or not size(stored.contentHeight) or not size(stored.density)) then
    return refuse 'has a content size or density that is not a positive number'
  end
  local given = (if stored.contentWidth == nil then 0 else 1)
    + (if stored.contentHeight == nil then 0 else 1)
    + (if stored.density == nil then 0 else 1)
  if current and given ~= 0 and given ~= 3 then
    return refuse 'has a content size or a density without the others'
  end
  if version < 3 and version >= 2 and type(stored.locked) ~= 'boolean' then
    return refuse 'has no boolean input lock'
  end
  local recognised = version >= 6 and kind == 'window'
  if recognised then
    for _, field in { 'title', 'workspace' } do
      local value = stored[field]
      if value ~= nil and type(value) ~= 'string' then
        return refuse(`has a {field} that is not a string`)
      end
    end
  end
  local tags, tagFailure = readTags(stored.tags, 'tag')
  if not tags then
    return refuse(assert(tagFailure))
  end
  local legacyTags: { string }? = nil
  if version < 5 then
    legacyTags, tags = tags, {}
  elseif stored.legacyTags ~= nil then
    local names, legacyFailure = readTags(stored.legacyTags, 'legacy tag')
    if not names then
      return refuse(assert(legacyFailure))
    end
    legacyTags = names
  end
  return {
    kind = kind,
    key = key,
    slot = slot,
    pose = stored.pose,
    width = stored.width,
    height = stored.height,
    contentWidth = if current then stored.contentWidth else nil,
    contentHeight = if current then stored.contentHeight else nil,
    density = if current then stored.density else nil,
    tags = tags,
    title = if recognised then stored.title else nil,
    workspace = if recognised then stored.workspace else nil,
    legacyTags = legacyTags,
    -- Only the versions that had an input lock carry one for the migration.
    locked = if version < 3 then version >= 2 and stored.locked == true else nil,
  }
end

return format
