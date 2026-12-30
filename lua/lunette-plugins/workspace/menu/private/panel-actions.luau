-- Provides workspace destinations and pin controls for a panel or its selected group.

local plugin = require '@lunette-plugin'
local menu = require '@lunette-contracts/menu'
local selection = require '@lunette-contracts/selection'
local workspaces = require '@lunette-contracts/workspaces'

local panelActions = {}

type Rows = { [string]: { label: string, registration: menu.Registration } }
type List = () -> { read [number]: workspaces.Workspace }

local function allPinned(service: workspaces.Service, members: workspaces.PanelList): boolean
  for _, member in members do
    if not service:isPinned(member) then
      return false
    end
  end
  return true
end

function panelActions.install(
  context: plugin.Context,
  menus: menu.Service,
  service: workspaces.Service,
  selected: () -> selection.Service?,
  ordered: List,
  onOrderChanged: ((() -> ()) -> ())?
): ()
  local function offered(panel: workspaces.Panel): boolean
    return service:canAssign(panel)
  end

  local function disabledReason(panel: workspaces.Panel): string?
    return if workspaces.together(service, selected(), panel) then nil else 'A selected panel cannot change workspaces.'
  end

  for _, pinned in { false, true } do
    menus:registerPanelAction(context, {
      id = if pinned then 'workspaces/unpin' else 'workspaces/pin',
      label = if pinned then 'Unpin from all workspaces' else 'Pin to all workspaces',
      group = 'Workspace membership',
      offers = function(panel: workspaces.Panel): boolean
        if not offered(panel) then
          return false
        end
        local members = workspaces.together(service, selected(), panel)
        return (members ~= nil and allPinned(service, members)) == pinned
      end,
      disabledReason = disabledReason,
      run = function(panel: workspaces.Panel): ()
        local members = workspaces.together(service, selected(), panel)
        if members then
          service:setPinnedMany(members, not pinned)
        end
      end,
    })
  end

  menus:registerPanelAction(context, {
    id = 'workspaces/send-to-new',
    label = 'New workspace',
    group = 'Workspace destinations',
    offers = offered,
    disabledReason = disabledReason,
    run = function(panel: workspaces.Panel): ()
      local members = workspaces.together(service, selected(), panel)
      if members then
        service:assignToNew(members)
      end
    end,
  })

  local rows: Rows = {}
  local function refresh(): ()
    local entries = ordered()
    local untouched = table.clone(rows)
    local digits = #tostring(#entries)
    for index, workspace in entries do
      local id = workspace.id
      local name = workspace.name or 'Unnamed workspace'
      local label = string.format('%0' .. tostring(digits) .. 'd. %s', index, name)
      local before = rows[id]
      untouched[id] = nil
      if not before or before.label ~= label then
        if before then
          before.registration:dispose()
        end
        rows[id] = {
          label = label,
          registration = menus:registerPanelAction(context, {
            id = 'workspaces/send/' .. id,
            label = label,
            group = 'Workspace destinations',
            offers = offered,
            disabledReason = disabledReason,
            trailing = function(panel: workspaces.Panel): string?
              return if service:memberships(panel)[id] then 'Current' else nil
            end,
            run = function(panel: workspaces.Panel): ()
              local members = workspaces.together(service, selected(), panel)
              if members then
                service:assignMany(members, id)
              end
            end,
          }),
        }
      end
    end
    for id, row in untouched do
      rows[id] = nil
      row.registration:dispose()
    end
  end

  service:onChanged(context, { run = refresh })
  if onOrderChanged then
    onOrderChanged(refresh)
  end
  refresh()
end

return panelActions
