-- Validates and atomically saves the workspace set and restart-persistent memberships.

local panelProperties = require '@lunette-contracts/panel-properties'
local file = require '@lunette-plugins/storage/versioned-file'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local state = require './state'

local store = {}
local FILE = 'workspaces.saved'
-- Version 2 adds the vanished workspaces.
local VERSION = 2

local function whole(value: unknown): boolean
  return type(value) == 'number' and value >= 1 and value < 2 ^ 53 and value % 1 == 0
end

local function keys(value: { [any]: any }, allowed: { [string]: boolean }): ()
  for key in value do
    assert(allowed[key], 'unknown field ' .. tostring(key))
  end
end

local function issued(id: unknown, nextId: number): boolean
  local number = if type(id) == 'string' then tonumber(string.match(id, '^w(%d+)$') or '') else nil
  return number ~= nil and whole(number) and number < nextId and id == 'w' .. number
end

local function decode(data: { [string]: any }): state.State
  keys(data, {
    workspaces = true,
    recent = true,
    nextId = true,
    panels = true,
    migrated = true,
    migrationNames = true,
    vanished = true,
  })
  assert(
    type(data.workspaces) == 'table' and type(data.recent) == 'table',
    'the workspace set and activation history are required'
  )
  assert(whole(data.nextId), 'the next workspace id is invalid')
  assert(
    type(data.panels) == 'table' and type(data.migrated) == 'boolean',
    'the panel map and migration state are required'
  )
  local current: state.State =
    { workspaces = {}, recent = {}, nextId = data.nextId, panels = {}, migrated = data.migrated, vanished = {} }
  if data.migrationNames ~= nil then
    assert(type(data.migrationNames) == 'table' and #data.migrationNames > 0, 'the migration names are invalid')
    local migrationNames: { string } = {}
    for index, name in data.migrationNames do
      assert(
        whole(index) and index <= #data.migrationNames and type(name) == 'string' and name ~= '',
        'a migration name is invalid'
      )
      migrationNames[index] = name
    end
    current.migrationNames = migrationNames
  end
  local names: { [string]: boolean } = {}
  local count = 0
  for id, item in data.workspaces do
    assert(issued(id, current.nextId), 'a workspace id is invalid')
    assert(type(item) == 'table', 'a workspace is not a record')
    keys(item, { name = true })
    local name = item.name
    if name ~= nil then
      assert(type(name) == 'string' and name ~= '' and not names[name], 'a workspace name is invalid or repeated')
      names[name] = true
    end
    current.workspaces[id] = table.freeze { id = id, name = name }
    count += 1
  end
  assert(count > 0 and #data.recent == count, 'the activation history must contain every workspace')
  local seen: { [string]: boolean } = {}
  for index, id in data.recent do
    assert(
      type(index) == 'number'
        and whole(index)
        and index <= count
        and type(id) == 'string'
        and current.workspaces[id]
        and not seen[id],
      'the activation history is invalid'
    )
    seen[id] = true
    current.recent[index] = id
  end
  if data.vanished ~= nil then
    assert(type(data.vanished) == 'table', 'the vanished workspaces are invalid')
    for index, id in data.vanished do
      assert(
        whole(index)
          and index <= #data.vanished
          and issued(id, current.nextId)
          and not current.workspaces[id]
          and not seen[id],
        'a vanished workspace is invalid'
      )
      seen[id] = true
      current.vanished[index] = id
    end
  end
  for key, entry in data.panels do
    local identity = if type(key) == 'string' then panelProperties.decodeId(key) else nil
    assert(
      identity and panelProperties.encodeId(identity) == key and type(entry) == 'table',
      'a saved panel is invalid'
    )
    keys(entry, { workspace = true, pinned = true, returns = true, legacy = true })
    assert(type(entry.pinned) == 'boolean' and type(entry.returns) == 'boolean', 'a saved panel has invalid flags')
    assert(entry.legacy == nil or entry.legacy == true, 'a saved panel has an invalid migration flag')
    assert(
      entry.workspace == nil or (current.workspaces[entry.workspace] and not entry.pinned),
      'a saved membership is invalid'
    )
    assert(not entry.legacy or identity.kind == 'window', 'only a window has a pending migrated membership')
    assert(not entry.returns or identity.kind ~= 'window', 'a window does not reserve a workspace across restarts')
    current.panels[key] = {
      value = table.freeze { workspace = entry.workspace, pinned = entry.pinned },
      returns = entry.returns,
      legacy = entry.legacy,
    }
  end
  return current
end

function store.open(names: { read [number]: string }): (state.State, (state.State) -> boolean)
  local function load(): state.State?
    local path = lovr.filesystem.getSaveDirectory() .. '/' .. FILE
    local text, reason = lovr.filesystem.read(path)
    if not text then
      if reason and reason ~= 'Not found' then
        error(reason or 'the file could not be read', 0)
      end
      return nil
    end
    local loaded = file.parse(text, FILE, VERSION)
    if loaded.kind == 'data' then
      return decode(loaded.data)
    elseif loaded.kind == 'fromTheFuture' then
      error(`version {loaded.found} is newer than version {VERSION}`, 0)
    elseif loaded.kind == 'broken' then
      error(loaded.message, 0)
    end
    return nil
  end
  local readable, current = pcall(load)
  if not readable then
    logging.report(`{FILE} is left alone: {tostring(current)}`, 'warn')
  end
  local function save(value: state.State): boolean
    if not readable then
      return false
    end
    local workspaceData: { [string]: { name: string? } } = {}
    for id, workspace in value.workspaces do
      workspaceData[id] = { name = workspace.name }
    end
    local panelData: { [string]: { workspace: string?, pinned: boolean, returns: boolean, legacy: boolean? } } = {}
    for key, entry in value.panels do
      panelData[key] = {
        workspace = entry.value.workspace,
        pinned = entry.value.pinned,
        returns = entry.returns,
        legacy = entry.legacy,
      }
    end
    local ok, failure = pcall(file.write, FILE, VERSION, {
      workspaces = workspaceData,
      recent = value.recent,
      nextId = value.nextId,
      panels = panelData,
      migrated = value.migrated,
      migrationNames = value.migrationNames,
      vanished = value.vanished,
    })
    if not ok then
      logging.report(`{FILE} could not be written: {tostring(failure)}`, 'warn')
    end
    return ok
  end
  return if readable and current then current else state.initial(names), save
end

return store
