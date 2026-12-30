-- Presents the searchable workspace switcher and owns its display order.
local plugin = require '@lunette-plugin'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'
local menu = require '@lunette-contracts/menu'
local selection = require '@lunette-contracts/selection'
local uiComponents = require '@lunette-contracts/ui-components'
local uiHost = require '@lunette-contracts/ui-host'
local workspaces = require '@lunette-contracts/workspaces'
local bindings = require '@self/private/bindings'
local panelActions = require '@self/private/panel-actions'
local management = require '@self/private/management'
local order = require '@self/private/order'

local NAME = 'desktop/workspace-menu'

return plugin.consumer<<{}, {}>> {
  name = NAME,
  requires = { menu.capability, workspaces.capability },
  init = function(context: plugin.Context, _settings: {}): ()
    local menus = context:require(menu.capability)
    local service = context:require(workspaces.capability)
    local ordered = order.open()
    local editor: management.Management? = nil
    local onOrderChanged: (() -> ())?
    local selectionConnection = plugin.connectOptional(context, NAME .. '/selection', selection.capability)
    local function selected(): selection.Service?
      local connection = selectionConnection()
      return if connection then connection.service else nil
    end

    local function refresh(): ()
      ordered.refresh(service:list())
      if editor then
        editor.refresh()
      end
    end
    local function move(id: workspaces.Id, delta: number): boolean
      if not ordered.move(id, delta) then
        return false
      end
      if editor then
        editor.refresh()
      end
      if onOrderChanged then
        onOrderChanged()
      end
      return true
    end
    local function nameActive(): ()
      if editor then
        editor.open(service:active().id)
      end
    end

    refresh()
    service:onChanged(context, { run = refresh })
    context:child(plugin.consumer<<{}, {}>>({
      name = NAME .. '/management',
      requires = { frame.capability, uiHost.capability, uiComponents.capability },
      init = function(child: plugin.Context, _childSettings: {}): ()
        local attached = management.attach(child, service, { list = ordered.list, move = move })
        child:effect(function(): () -> ()
          editor = attached
          return function(): ()
            editor = nil
          end
        end)
      end,
    }).definition)
    panelActions.install(context, menus, service, selected, ordered.list, function(listener: () -> ()): ()
      onOrderChanged = listener
    end)
    context:child(plugin.consumer<<{}, {}>>({
      name = NAME .. '/input',
      requires = { frame.capability, interaction.capability },
      init = function(child: plugin.Context, _childSettings: {}): ()
        bindings.install(child, {
          service = service,
          frames = child:require(frame.capability),
          interaction = child:require(interaction.capability),
          selection = selected,
          ordered = ordered.list,
          reorderActive = function(delta: number): ()
            move(service:active().id, delta)
          end,
          nameActive = nameActive,
        })
      end,
    }).definition)
    menus:register(context, {
      id = NAME,
      label = 'Workspaces',
      group = menu.TOP,
      order = 1.5,
      submenu = function(): { menu.Item }
        local entries: { menu.Item } = {}
        if editor then
          table.insert(entries, {
            id = 'manage',
            label = 'Manage workspaces',
            group = 'Workspaces',
            order = 0,
            run = function(origin: menu.Origin): ()
              origin.close()
              if editor then
                editor.open(nil)
              end
            end,
          })
        end
        local active = service:active().id
        for index, workspace in ordered.list() do
          local id = workspace.id
          table.insert(entries, {
            id = 'workspace/' .. id,
            label = management.label(workspace),
            group = 'Workspaces',
            order = index,
            trailing = if id == active then 'Active' else nil,
            run = function(origin: menu.Origin): ()
              -- Close the menu before the provider restores focus in the destination workspace.
              origin.close()
              service:activate(id)
            end,
          })
        end
        return entries
      end,
    })
  end,
}
