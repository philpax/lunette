-- Provides the selection, the set of targets that the precise tools act on, which holds at most one target. It
-- contributes the adjust action to the panel context menu, registers the adjust binding over the panel under the mouse
-- cursor, and drops a target that closes or is hidden. Selection starts no session and takes no keyboard focus. See
-- README.md.
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local contract = require '@lunette-contracts/selection'
local frame = require '@lunette-contracts/frame'
local inspection = require '@lunette-contracts/inspection'
local interaction = require '@lunette-contracts/interaction'
local menu = require '@lunette-contracts/menu'
local listeners = require '@lunette-plugins/registration/listeners'
local registrations = require '@lunette-plugins/input/binding-registrations'

type Target = contract.Target
type Surface = interaction.Surface

-- Selecting a target replaces the selection, so it holds one target until #98 raises the limit.
local LIMIT = 1

-- The panel that a surface stands for: the surface that an attached surface, such as a titlebar, directs its grab to,
-- or the surface itself.
local function panelOf(surface: Surface): Surface
  local redirect = surface.grabTarget
  local owner = if redirect then redirect(surface) else nil
  return owner or surface
end

-- The child activation that contributes the adjust action while a menu provider runs.
local function adjustAction(service: interaction.Service, adjust: (Target) -> boolean): plugin.Definition<{}>
  return plugin.consumer<<{}, {}>>({
    name = 'selection/menu',
    requires = { menu.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local menus: menu.Service = child:require(menu.capability)
      menus:registerPanelAction(child, {
        id = 'selection/adjust',
        label = 'Adjust',
        group = 'Transform',
        offers = function(surface: Surface): boolean
          return service:targetFor(surface) ~= nil
        end,
        run = function(surface: Surface): ()
          local target = service:targetFor(surface)
          if target and child:active() then
            adjust(target)
          end
        end,
      })
    end,
  }).definition
end

local function build(context: plugin.Context): contract.Service
  local service: interaction.Service = context:require(interaction.capability)
  local frames: frame.Service = context:require(frame.capability)
  local members: { Target } = {}
  local changed = listeners.new<<() -> ()>>(context)
  local bound: registrations.Set

  -- The selection context applies to every input method while the set holds a target, so the bindings that act on
  -- the selection, such as the nudges, apply only then.
  local function notify(): ()
    bound:hold('selection', if #members > 0 then bindings.METHODS else {})
    changed:each('selection: listener', function(run: () -> ()): ()
      run()
    end)
  end

  local function checked(target: unknown, operation: string): Target
    if type(target) ~= 'table' then
      error(`selection: {operation} takes a target, not a {type(target)}`, 3)
    end
    return target :: Target
  end

  local function selected(target: Target): boolean
    return table.find(members, target) ~= nil
  end

  local function select(target: Target): boolean
    if target.dead or target.hidden then
      return false
    end
    if #members == 1 and members[1] == target then
      return true
    end
    table.clear(members)
    members[1] = target
    notify()
    return true
  end

  local function clear(): ()
    if #members > 0 then
      table.clear(members)
      notify()
    end
  end

  -- The adjust action and binding select a target, or clear the selection when the target is already selected.
  local function adjust(target: Target): boolean
    if selected(target) then
      clear()
      return false
    end
    return select(target)
  end

  bound = registrations.connect(context, 'selection/bindings', {
    {
      name = 'adjust',
      description = 'Selects the panel, or clears the selection when the panel is already selected.',
      context = 'always',
      keyboardMouse = {
        label = 'Super+A over a panel',
        inputs = { { kind = 'key', controls = { 'a' }, modifiers = { 'lunette' } } },
      },
      run = function(): ()
        local hovered = if context:active() then service:hoveredBy 'mouse' else nil
        local target = if hovered then service:targetFor(panelOf(hovered)) else nil
        if target then
          adjust(target)
        elseif context:active() then
          service:refused(context, { action = 'adjust' })
        end
      end,
    },
  })
  context:child(adjustAction(service, adjust))

  -- A target that closed or was hidden leaves the set at the next update.
  frames:onUpdate(context, {
    phase = 'scene',
    run = function(_dt: number): ()
      for index = #members, 1, -1 do
        local target = members[index]
        if target.dead or target.hidden then
          table.remove(members, index)
          notify()
        end
      end
    end,
  })

  return {
    inspect = function(_self: contract.Service): inspection.Snapshot
      return inspection.snapshot(changed:inspect 'selection.onChanged', { selected = #members, limit = LIMIT }, {
        'selected targets are not retained as inspection ids',
      })
    end,
    targets = function(_self: contract.Service): { read [number]: Target }
      return table.freeze(table.clone(members))
    end,
    selected = function(_self: contract.Service, target: Target): boolean
      return selected(checked(target, 'selected'))
    end,
    select = function(_self: contract.Service, target: Target): boolean
      return select(checked(target, 'select'))
    end,
    clear = function(_self: contract.Service): ()
      clear()
    end,
    onChanged = function(_self: contract.Service, owner: contract.Owner, listener: contract.Listener): plugin.Effect
      context:checkOwner(owner)
      listeners.check('selection onChanged', listener)
      return changed:add(owner, listener.run)
    end,
  }
end

export type Config = {}
export type Settings = {}
export type Service = contract.Service

return plugin.provider<<Config, Settings, Service>> {
  name = 'selection',
  capability = contract.capability,
  requires = { interaction.capability, frame.capability },
  build = build,
}
