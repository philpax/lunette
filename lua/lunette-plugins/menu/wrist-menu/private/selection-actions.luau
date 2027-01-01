-- Registers the wrist menu's selection actions while the selection provider is available.
local menu = require '@lunette-contracts/menu'
local plugin = require '@lunette-plugin'
local selection = require '@lunette-contracts/selection'

local selectionActions = {}

function selectionActions.connect(context: plugin.Context): ()
  context:child(plugin.consumer<<{}, {}>>({
    name = 'desktop/menu/selection',
    requires = { menu.capability, selection.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local menus = child:require(menu.capability)
      local selected = child:require(selection.capability)
      local mode = menus:register(child, {
        id = 'selection/mode',
        label = 'Select panels',
        group = menu.TOP,
        order = 5,
        selected = selected:mode(),
        run = function(): ()
          selected:setMode(not selected:mode())
        end,
      })
      menus:register(child, {
        id = 'selection/all',
        label = 'Select all',
        group = menu.TOP,
        order = 6,
        run = function(): ()
          selected:selectAll()
        end,
      })
      local none = menus:register(child, {
        id = 'selection/none',
        label = 'Select none',
        group = menu.TOP,
        order = 7,
        enabled = #selected:targets() > 0,
        run = function(): ()
          selected:clear()
        end,
      })
      selected:onModeChanged(child, {
        run = function(): ()
          mode:update { selected = selected:mode() }
        end,
      })
      selected:onChanged(child, {
        run = function(): ()
          none:update { enabled = #selected:targets() > 0 }
        end,
      })
    end,
  }).definition)
end

return selectionActions
