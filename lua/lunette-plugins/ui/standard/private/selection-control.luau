-- Keeps the header toggle in sync with the current selection and eligibility of the surface it represents.
local frame = require '@lunette-contracts/frame'
local plugin = require '@lunette-plugin'
local selection = require '@lunette-contracts/selection'
local uiHost = require '@lunette-contracts/ui-host'
local icons = require './icons'

local selectionControl = {}

export type Control = (state: { read [string]: any }, act: uiHost.Actions) -> uiHost.Element?

type Watch = (selection.Service?) -> boolean

function selectionControl.connect(context: plugin.Context): Control
  local frames = context:require(frame.capability)
  local connection = plugin.connectOptional(context, 'ui-standard/selection', selection.capability)
  local watches: { [Watch]: boolean } = {}

  local function targetFor(service: selection.Service?, act: uiHost.Actions): selection.Target?
    local surface = act.surface()
    return if service and surface then service:forSurface(surface) else nil
  end

  -- A panel can stop being grabbable or change locks without a selection membership event.
  frames:onUpdate(context, {
    phase = 'scene',
    order = -101,
    run = function(): ()
      local current = connection()
      local service = if current then current.service else nil
      for watch in watches do
        if not watch(service) then
          watches[watch] = nil
        end
      end
    end,
  })

  return function(state: { read [string]: any }, act: uiHost.Actions): uiHost.Element?
    if not state.watchesSelection then
      act.setState { watchesSelection = true }
      local function watch(service: selection.Service?): boolean
        local live = false
        -- The host calls this function only while the node exists.
        act.setState(function(): { [string]: any }
          live = true
          local target = targetFor(service, act)
          return {
            selectionShown = target ~= nil,
            selectionActive = if service and target then service:selected(target) else false,
            selectionReason = if service and target then service:toggleReason(target) or false else false,
          }
        end)
        return live
      end
      watches[watch] = true
    end
    local current = connection()
    local service = if current then current.service else nil
    local target = targetFor(service, act)
    if not service or not target then
      return nil
    end
    local selected = service:selected(target)
    return uiHost.element('lunette/button', {
      key = 'selection',
      label = if selected then 'Remove from selection' else 'Add to selection',
      icon = if selected then icons.deselect else icons.select,
      variant = 'band',
      active = selected,
      disabledReason = service:toggleReason(target),
      onActivate = function(): ()
        local latest = connection()
        local live = if latest then targetFor(latest.service, act) else nil
        if latest and live then
          latest.service:toggle(live)
        end
      end,
    })
  end
end

return selectionControl
