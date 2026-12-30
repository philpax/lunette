-- Owns the selected members and the rigid target for precise tools. It contributes the Adjust action and binding.
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local contract = require '@lunette-contracts/selection'
local frame = require '@lunette-contracts/frame'
local inspection = require '@lunette-contracts/inspection'
local interaction = require '@lunette-contracts/interaction'
local menu = require '@lunette-contracts/menu'
local uiComponents = require '@lunette-contracts/ui-components'
local listeners = require '@lunette-plugins/registration/listeners'
local registrations = require '@lunette-plugins/input/binding-registrations'

type Target = contract.Target
type Surface = interaction.Surface

-- The child activation that contributes the adjust action while a menu provider runs.
local function adjustAction(service: interaction.Service, select: (Target) -> boolean): plugin.Definition<{}>
  return plugin.consumer<<{}, {}>>({
    name = 'selection/menu',
    requires = { menu.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local menus: menu.Service = child:require(menu.capability)
      local components = plugin.connectOptional(child, 'selection/menu/settings', uiComponents.capability)
      menus:registerPanelAction(child, {
        id = 'selection/adjust',
        label = 'Adjust',
        group = 'Transform',
        offers = function(surface: Surface): boolean
          return service:targetFor(surface) ~= nil
        end,
        run = function(surface: Surface): ()
          local target = service:targetFor(surface)
          if target and child:active() and select(target) then
            local settings = components()
            if settings then
              settings.service:openSettings(surface)
            end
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
  table.freeze(members)
  local tool: Target? = nil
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

  local function eligible(target: Target, grouped: boolean): boolean
    return not target.dead and not target.hidden and not target.members and (not grouped or not target.transformLocked)
  end

  local function replace(nextMembers: { Target }): boolean
    local first = nextMembers[1]
    local nextTool: Target? = first
    local grouped = #nextMembers > 1
    for _, target in nextMembers do
      if not eligible(target, grouped) then
        return false
      end
    end
    if #nextMembers == #members then
      local same = true
      for index, target in nextMembers do
        same = same and members[index] == target
      end
      if same then
        return true
      end
    end
    if grouped then
      nextTool = service:groupTarget(nextMembers)
      if nextTool == nil then
        return false
      end
    end
    members, tool = table.freeze(nextMembers), nextTool
    notify()
    return true
  end

  local function select(target: Target): boolean
    return replace { target }
  end

  local function clear(): ()
    replace {}
  end

  -- The existing adjust binding toggles the panel under the cursor.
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
      title = 'Adjust precisely',
      description = 'Selects the panel, or clears the selection when the panel is already selected.',
      context = 'always',
      subject = 'panel',
      keyboardMouse = {
        label = 'Super+A over a panel',
        inputs = { { kind = 'key', controls = { 'a' }, modifiers = { 'lunette' } } },
      },
      run = function(): ()
        local under = if context:active() then service:under 'mouse' else nil
        local target = if under then service:targetFor(under.panel) else nil
        if target then
          adjust(target)
        elseif context:active() then
          service:refused(context, { action = 'adjust' })
        end
      end,
    },
  })
  context:child(adjustAction(service, select))

  frames:onUpdate(context, {
    phase = 'scene',
    run = function(_dt: number): ()
      local remaining: { Target } = {}
      local grouped = #members > 1
      for _, target in members do
        if eligible(target, grouped) then
          remaining[#remaining + 1] = target
        end
      end
      if #remaining ~= #members then
        replace(remaining)
      end
    end,
  })

  return {
    inspect = function(_self: contract.Service): inspection.Snapshot
      return inspection.snapshot(changed:inspect 'selection.onChanged', { selected = #members }, {
        'selected targets are not retained as inspection ids',
      })
    end,
    targets = function(_self: contract.Service): { read [number]: Target }
      return members
    end,
    toolTarget = function(_self: contract.Service): Target?
      return tool
    end,
    selected = function(_self: contract.Service, target: Target): boolean
      return selected(checked(target, 'selected'))
    end,
    select = function(_self: contract.Service, target: Target): boolean
      return select(checked(target, 'select'))
    end,
    add = function(_self: contract.Service, given: Target): boolean
      local target = checked(given, 'add')
      if selected(target) then
        return true
      end
      local nextMembers = table.clone(members)
      nextMembers[#nextMembers + 1] = target
      return replace(nextMembers)
    end,
    remove = function(_self: contract.Service, given: Target): boolean
      local index = table.find(members, checked(given, 'remove'))
      if index == nil then
        return false
      end
      local nextMembers: { Target } = {}
      for position, target in members do
        if position ~= index and eligible(target, #members > 1) then
          nextMembers[#nextMembers + 1] = target
        end
      end
      return replace(nextMembers)
    end,
    replace = function(_self: contract.Service, given: { read [number]: Target }): boolean
      if type(given) ~= 'table' then
        error('selection: replace takes an array of targets', 2)
      end
      local nextMembers: { Target } = {}
      local seen: { [Target]: boolean } = {}
      for _, entry in given do
        local target = checked(entry, 'replace')
        if not seen[target] then
          nextMembers[#nextMembers + 1] = target
          seen[target] = true
        end
      end
      return replace(nextMembers)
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
