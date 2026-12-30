-- Owns workspace records and membership values without acquiring resources or reading the scene.

local contract = require '@lunette-contracts/workspaces'

local state = {}

export type Id = contract.Id
export type Workspace = contract.Workspace
export type Membership = { read workspace: Id?, read pinned: boolean }
export type Saved = { read value: Membership, read returns: boolean, read legacy: boolean? }

export type State = {
  workspaces: { [Id]: Workspace },
  -- Least to most recently active. Unvisited workspaces precede visited workspaces.
  recent: { Id },
  nextId: number,
  panels: { [string]: Saved },
  migrated: boolean,
  migrationNames: { string }?,
}

state.NONE = table.freeze { pinned = false } :: Membership

function state.equal(a: Membership, b: Membership): boolean
  return a.workspace == b.workspace and a.pinned == b.pinned
end

function state.member(id: Id): Membership
  return table.freeze { workspace = id, pinned = false }
end

function state.add(current: State, name: string?): Workspace
  local workspace: Workspace = table.freeze { id = 'w' .. current.nextId, name = name }
  current.nextId += 1
  current.workspaces[workspace.id] = workspace
  table.insert(current.recent, 1, workspace.id)
  return workspace
end

function state.initial(names: { read [number]: string }): State
  local current: State = { workspaces = {}, recent = {}, nextId = 1, panels = {}, migrated = false }
  for _, name in names do
    state.add(current, name)
  end
  return current
end

function state.active(current: State): Workspace
  return current.workspaces[current.recent[#current.recent]]
end

function state.activate(current: State, id: Id): ()
  table.remove(current.recent, assert(table.find(current.recent, id)))
  table.insert(current.recent, id)
end

function state.remove(current: State, id: Id): ()
  current.workspaces[id] = nil
  table.remove(current.recent, assert(table.find(current.recent, id)))
end

function state.resolve(current: State, value: Membership): Membership
  if value.workspace and not current.workspaces[value.workspace] then
    return state.member(state.active(current).id)
  end
  return value
end

return state
