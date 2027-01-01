-- Workspace identity, membership, and activation, independent of tags and switcher layout.

local plugin = require '@lunette-plugin'
local selection = require '@lunette-contracts/selection'
local vocabulary = require '@lunette-contracts/vocabulary'

local workspaces = {}

export type Id = string
export type Panel = vocabulary.Surface

export type Workspace = {
  read id: Id,
  read name: string?,
}

export type PanelList = { read [number]: Panel }
export type Memberships = { read [Id]: true }
export type Listener = { read run: () -> () }

-- Panels that move with the user from one active workspace to the next, such as the panels that a grab holds.
export type Carry = {
  -- Keeps the panels where the carry took them. Their changes of workspace are one undoable change, recorded under the
  -- coalescing key when one is given.
  read commit: (Carry, historyKey: string?) -> (),
  -- Returns each panel that is still where the carry took it to the workspace it came from.
  read cancel: (Carry) -> (),
}

export type Service = {
  -- The order of a listing carries no meaning.
  read list: (Service) -> { Workspace },
  read active: (Service) -> Workspace,
  read activate: (Service, Id) -> (boolean, string?),
  read create: (Service) -> Workspace,
  read rename: (Service, Id, string) -> (boolean, string?),
  -- The workspace that receives the deleted workspace's members, or nil if deletion is unavailable.
  read deletionTarget: (Service, Id) -> Workspace?,
  read delete: (Service, Id) -> (boolean, string?),
  read members: (Service, Id) -> { Panel },
  read memberships: (Service, Panel) -> Memberships,
  -- The panels that show in every workspace, which are members of none.
  read pinned: (Service) -> { Panel },
  read isPinned: (Service, Panel) -> boolean,
  read canAssign: (Service, Panel) -> boolean,
  read assign: (Service, Panel, Id?) -> (boolean, string?),
  -- Group operations validate all panels before making one undoable change.
  read assignMany: (Service, PanelList, Id?) -> (boolean, string?),
  -- Creates a workspace and assigns its first members without activating it.
  read assignToNew: (Service, PanelList) -> (Workspace?, string?),
  read setPinnedMany: (Service, PanelList, boolean) -> (boolean, string?),
  read pin: (Service, Panel) -> (boolean, string?),
  read unpin: (Service, Panel) -> (boolean, string?),
  -- Carries the panels that belong to a workspace until the carry ends, and keeps the workspaces they came from. The end
  -- of the owner cancels it.
  read carry: (Service, plugin.Owner, PanelList) -> Carry,
  -- Holds an existing workspace against automatic removal, not explicit deletion, for the owner's lifetime.
  read hold: (Service, plugin.Owner, Id) -> plugin.Effect,
  read onChanged: (Service, plugin.Owner, Listener) -> plugin.Effect,
}

export type Capability = plugin.Capability<Service>
workspaces.capability = plugin.capability<<Service>> { name = 'lunette/workspaces', version = 4 }

-- The panels that an action on a panel applies to: the whole selection when the panel is in it, and otherwise the panel
-- alone. Nil when one of them cannot change workspaces, because a group action never leaves a member behind.
function workspaces.together(service: Service, selected: selection.Service?, panel: Panel): PanelList?
  if not service:canAssign(panel) then
    return nil
  end
  local targets: { read [number]: selection.Target } = if selected then selected:targets() else {}
  local belongs = false
  for _, target in targets do
    belongs = belongs or target.surface == panel
  end
  if not belongs then
    return { panel }
  end
  local members: { Panel } = {}
  for _, target in targets do
    local member = target.surface
    if not member or not service:canAssign(member) then
      return nil
    end
    table.insert(members, member)
  end
  return members
end

-- A refusal reason for a panel that belongs only to inactive workspaces.
function workspaces.otherWorkspaceReason(service: Service, panel: Panel): string?
  if service:isPinned(panel) then
    return nil
  end
  local membership = service:memberships(panel)
  if membership[service:active().id] then
    return nil
  end
  local named: { string } = {}
  local unnamed = false
  for _, workspace in service:list() do
    if membership[workspace.id] then
      if workspace.name then
        table.insert(named, workspace.name)
      else
        unnamed = true
      end
    end
  end
  table.sort(named)
  if named[1] then
    return `the panel is in workspace '{named[1]}'`
  elseif unnamed then
    return 'the panel is in an unnamed workspace'
  end
  return nil
end

return workspaces
