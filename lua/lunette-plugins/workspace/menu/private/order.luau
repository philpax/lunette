-- Stores the switcher's display order independently of workspace identity and activation.
local workspaces = require '@lunette-contracts/workspaces'
local file = require '@lunette-plugins/storage/versioned-file'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'

local order = {}
local FILE, VERSION = 'workspace-order.saved', 1

export type List = {
  read list: () -> { workspaces.Workspace },
  read refresh: ({ workspaces.Workspace }) -> (),
  read move: (workspaces.Id, number) -> boolean,
}

local function load(): { workspaces.Id }
  local path = lovr.filesystem.getSaveDirectory() .. '/' .. FILE
  local text, reason = lovr.filesystem.read(path)
  if not text then
    if reason and reason ~= 'Not found' then
      error(reason, 0)
    end
    return {}
  end
  local loaded = file.parse(text, FILE, VERSION)
  if loaded.kind == 'fromTheFuture' then
    error(`version {loaded.found} is newer than version {VERSION}`, 0)
  elseif loaded.kind == 'broken' then
    error(loaded.message, 0)
  elseif loaded.kind ~= 'data' then
    return {}
  end
  local ids = loaded.data.ids
  assert(type(ids) == 'table', 'the workspace id list is required')
  for key in loaded.data do
    assert(key == 'ids', 'unknown field ' .. tostring(key))
  end
  local seen: { [workspaces.Id]: true } = {}
  for index, id in ids do
    assert(
      type(index) == 'number'
        and index >= 1
        and index <= #ids
        and index % 1 == 0
        and type(id) == 'string'
        and id ~= ''
        and not seen[id],
      'the workspace id list is invalid'
    )
    seen[id] = true
  end
  for index = 1, #ids do
    assert(ids[index] ~= nil, 'the workspace id list is sparse')
  end
  return ids
end

local function before(a: workspaces.Id, b: workspaces.Id): boolean
  -- The shipped provider gives the initial set sequential IDs. Other IDs only need a deterministic order.
  local first, second = string.match(a, '^w([1-9]%d*)$'), string.match(b, '^w([1-9]%d*)$')
  if first and second and #first ~= #second then
    return #first < #second
  elseif (first ~= nil) ~= (second ~= nil) then
    return first ~= nil
  end
  return a < b
end

function order.open(): List
  local readable, loaded = pcall(load)
  if not readable then
    logging.report(`{FILE} is left alone: {tostring(loaded)}`, 'warn')
  end
  local ids: { workspaces.Id } = if readable then loaded else {}
  local entries: { [workspaces.Id]: workspaces.Workspace } = {}
  local saved = table.clone(ids)

  local function persist(): ()
    if not readable then
      return
    end
    if #ids == #saved then
      local same = true
      for index, id in ids do
        if saved[index] ~= id then
          same = false
          break
        end
      end
      if same then
        return
      end
    end
    local ok, failure = pcall(file.write, FILE, VERSION, { ids = ids })
    if ok then
      saved = table.clone(ids)
    else
      logging.report(`{FILE} could not be written: {tostring(failure)}`, 'warn')
    end
  end

  return table.freeze {
    list = function(): { workspaces.Workspace }
      local result: { workspaces.Workspace } = {}
      for index, id in ids do
        result[index] = entries[id]
      end
      return result
    end,
    refresh = function(listed: { workspaces.Workspace }): ()
      local fresh: { [workspaces.Id]: true } = {}
      table.clear(entries)
      for _, workspace in listed do
        entries[workspace.id] = workspace
        fresh[workspace.id] = true
      end
      local kept: { workspaces.Id } = {}
      for _, id in ids do
        if fresh[id] then
          table.insert(kept, id)
          fresh[id] = nil
        end
      end
      local appended: { workspaces.Id } = {}
      for id in fresh do
        table.insert(appended, id)
      end
      table.sort(appended, before)
      for _, id in appended do
        table.insert(kept, id)
      end
      ids = kept
      persist()
    end,
    move = function(id: workspaces.Id, delta: number): boolean
      local from = table.find(ids, id)
      if not from or (delta ~= -1 and delta ~= 1) then
        return false
      end
      local to = from + delta
      if to < 1 or to > #ids then
        return false
      end
      ids[from], ids[to] = ids[to], ids[from]
      persist()
      return true
    end,
  }
end

return order
