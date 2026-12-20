-- Contributes the gizmo's hide and frame-axes toggles to the Transform section's outlet while the UI host and the
-- standard kinds run, so a user reaches both in VR without the gizmo importing the section's owner.
local plugin = require '@lunette-plugin'
local uiHost = require '@lunette-contracts/ui-host'
local uiComponents = require '@lunette-contracts/ui-components'
local transform = require '@lunette-contracts/transform'
local ui = require '@lunette-plugins/ui/react'

local toggles = {}

-- The choices that the toggles show, which the gizmo saves as settings.
export type Choices = { read hidden: boolean, read frameAxes: boolean }
export type Choice = 'hidden' | 'frameAxes'

-- The child activation that contributes the toggles. They show the store's choices and set a choice through `set`.
function toggles.definition(store: ui.Store<Choices>, set: (Choice, boolean) -> ()): plugin.Definition<{}>
  local Controls = ui.component('GizmoControls', function(_props: {}?): ui.Child
    local c = ui.useComponents()
    local choices = ui.useStore(store)
    return c.Column {
      key = 'gizmo',
      c.Toggle {
        key = 'hidden',
        label = 'Hide gizmo',
        value = choices.hidden,
        onChange = function(value: boolean): ()
          set('hidden', value)
        end,
      },
      c.Toggle {
        key = 'frame-axes',
        label = 'Workspace axes',
        detail = "The gizmo's handles follow the workspace rather than the panel.",
        value = choices.frameAxes,
        onChange = function(value: boolean): ()
          set('frameAxes', value)
        end,
      },
    }
  end)
  return plugin.consumer<<{}, {}>>({
    name = 'desktop/gizmo/controls',
    requires = { uiHost.capability, uiComponents.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      ui.contribute(child, transform.controls, Controls, { components = child:require(uiComponents.capability) })
    end,
  }).definition
end

return toggles
