-- Connects toolkit panel lifetimes and explicit opens to workspace membership.

local plugin = require '@lunette-plugin'
local ui = require '@lunette-contracts/ui-host'
local properties = require '@lunette-contracts/panel-properties'
local contract = require '@lunette-contracts/workspaces'
local state = require './state'
local visibility = require './visibility'

local toolkit = {}

type Hooks = {
  read active: () -> state.Id,
  read saved: (string?) -> state.Saved?,
  read added: (contract.Panel, visibility.Record, state.Membership) -> (),
  read removed: (contract.Panel, boolean) -> (),
  read opened: (contract.Panel) -> (),
}

function toolkit.attach(context: plugin.Context, hooks: Hooks): ()
  local serial = 0
  context:child(plugin.consumer<<{}, {}>>({
    name = 'workspaces/toolkit',
    requires = { ui.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local host = child:require(ui.capability)
      local surfaces: { [ui.Panel]: contract.Panel } = {}
      local function added(panel: ui.Panel, options: ui.PanelOptions, present: boolean): ()
        local surface = panel:surface()
        if panel.dead or panel.workspaceExcluded or not surface then
          return
        end
        local name = panel.persistenceKey
        local key = if name then properties.encodeId { kind = 'toolkit', name = name } else nil
        local saved = hooks.saved(key)
        local value = if saved and (saved.value.pinned or present or options.openReason == 'restore')
          then saved.value
          else state.member(hooks.active())
        serial += 1
        surfaces[panel] = surface
        hooks.added(surface, {
          subject = 'workspace/' .. (key or 'toolkit-live/' .. serial),
          key = key,
          returns = key ~= nil,
          value = value,
          opened = value,
          alive = function(): boolean
            return not panel.dead
          end,
          hide = function(): plugin.Effect
            return host:setPanelHidden(child, panel, true)
          end,
        }, value)
      end
      host:onPanelAdded(child, {
        run = function(panel: ui.Panel, options: ui.PanelOptions): ()
          added(panel, options, false)
        end,
      })
      host:onPanelRemoved(child, {
        run = function(panel: ui.Panel, reason: ui.RemovalReason): ()
          local surface = surfaces[panel]
          if surface then
            surfaces[panel] = nil
            hooks.removed(surface, reason == 'explicit')
          end
        end,
      })
      host:onPanelOpened(child, {
        run = function(panel: ui.Panel): ()
          local surface = surfaces[panel]
          if surface then
            hooks.opened(surface)
          end
        end,
      })
      child:effect(function(): () -> ()
        return function(): ()
          for _, surface in surfaces do
            hooks.removed(surface, false)
          end
        end
      end)
      for _, entry in host:panels() do
        added(entry.panel, entry.options, true)
      end
    end,
  }).definition)
end

return toolkit
