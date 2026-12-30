-- Owns the selected members, their tool target, and selection input policy.
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local contract = require '@lunette-contracts/selection'
local frame = require '@lunette-contracts/frame'
local inspection = require '@lunette-contracts/inspection'
local interaction = require '@lunette-contracts/interaction'
local menu = require '@lunette-contracts/menu'
local panels = require '@lunette-contracts/panels'
local surfaces = require '@lunette-contracts/surfaces'
local workspaces = require '@lunette-contracts/workspaces'
local focus = require '@lunette-contracts/focus'
local uiComponents = require '@lunette-contracts/ui-components'
local listeners = require '@lunette-plugins/registration/listeners'
local registrations = require '@lunette-plugins/input/binding-registrations'

type Target = contract.Target
type Surface = interaction.Surface

-- The child activation that contributes the adjust action while a menu provider runs.
local function panelActions(selection: contract.Service, adjust: (Target, Surface) -> ()): plugin.Definition<{}>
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
          return selection:forSurface(surface) ~= nil
        end,
        run = function(surface: Surface): ()
          local target = selection:forSurface(surface)
          if target and child:active() then
            adjust(target, surface)
          end
        end,
      })
      for _, row in
        {
          { id = 'selection/add', label = 'Add to selection', selected = false },
          { id = 'selection/remove', label = 'Remove from selection', selected = true },
        }
      do
        menus:registerPanelAction(child, {
          id = row.id,
          label = row.label,
          group = 'Selection',
          offers = function(surface: Surface): boolean
            local target = selection:forSurface(surface)
            return target ~= nil and selection:selected(target) == row.selected
          end,
          disabledReason = function(surface: Surface): string?
            local target = selection:forSurface(surface)
            return if target then selection:toggleReason(target) else 'This panel cannot be selected.'
          end,
          run = function(surface: Surface): ()
            local target = selection:forSurface(surface)
            if target then
              selection:toggle(target)
            end
          end,
        })
      end
      menus:registerPanelAction(child, {
        id = 'selection/all',
        label = 'Select all',
        group = 'Selection',
        run = function(_surface: Surface): ()
          selection:selectAll()
        end,
      })
    end,
  }).definition
end

local function build(context: plugin.Context): contract.Service
  local service: interaction.Service = context:require(interaction.capability)
  local frames: frame.Service = context:require(frame.capability)
  local offered = plugin.connectOptional(context, 'selection/surfaces', surfaces.capability)
  local nativePanels = plugin.connectOptional(context, 'selection/panels', panels.capability)
  local focused = plugin.connectOptional(context, 'selection/focus', focus.capability)
  local spaces = plugin.connectOptional(context, 'selection/workspaces', workspaces.capability)
  local components = plugin.connectOptional(context, 'selection/settings', uiComponents.capability)
  local members: { Target } = {}
  table.freeze(members)
  local tool: Target? = nil
  local changed = listeners.new<<() -> ()>>(context)
  local modeChanged = listeners.new<<() -> ()>>(context)
  local mode = false
  local modeRevision = 0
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

  local function isPanel(surface: Surface): boolean
    return surface.kind ~= nil or surface.selectable == true
  end

  local function forSurface(surface: Surface): Target?
    local redirect = surface.grabTarget
    local owner = if redirect then redirect(surface) else nil
    local panel = owner or surface
    if surface.dead or panel.dead or panel.hidden or not isPanel(panel) then
      return nil
    end
    return service:targetFor(panel)
  end

  -- Selects only the panel, which shows the gizmo, and opens its Settings popup.
  local function adjust(target: Target, surface: Surface?): ()
    local connection = components()
    local at = target.surface or surface
    if select(target) and connection and at then
      connection.service:openSettings(at)
    end
  end

  -- What the adjust binding acts on: the panel under the mouse cursor, which a popup of the panel stands for as well, or
  -- the one selected panel over empty space.
  local function adjustable(): Target?
    local under = service:under 'mouse'
    if not under then
      return if #members == 1 then members[1] else nil
    end
    local at: Surface? = under.surface
    while at do
      local target = forSurface(at)
      if target then
        return target
      end
      at = at.above
    end
    return forSurface(under.panel)
  end

  -- Adjusts the panel, or stops when its popup is open already.
  local function toggleAdjust(): ()
    if not context:active() then
      return
    end
    local target = adjustable()
    if not target then
      service:refused(context, { action = 'adjust' })
      return
    end
    local connection = components()
    local surface = target.surface
    local adjusting = if connection and surface
      then connection.service:closeSettings(surface)
      else #members == 1 and selected(target)
    if not adjusting then
      adjust(target, surface)
    elseif #members == 1 and selected(target) then
      clear()
    end
  end

  -- This is the enumeration policy shared by Select all and transient, empty-space transforms. With workspaces, it is
  -- the members of the active one, which leaves out pinned panels and those outside workspaces.
  local function allTargets(): { Target }
    local result: { Target } = {}
    local seen: { [Surface]: boolean } = {}
    local connection = spaces()
    local active = if connection then connection.service:active().id else nil
    local function included(surface: Surface): boolean
      return connection == nil or active == nil or connection.service:memberships(surface)[active] == true
    end
    local function consider(surface: Surface): ()
      if isPanel(surface) and not seen[surface] and not surface.transformLocked and included(surface) then
        local target = forSurface(surface)
        if target and target.supports.pose then
          seen[surface] = true
          result[#result + 1] = target
        end
      end
    end
    local native = nativePanels()
    if native then
      for _, surface in native.service:all() do
        consider(surface)
      end
    end
    local listing = offered()
    if listing then
      for _, surface in listing.service:all() do
        consider(surface)
      end
    end
    return result
  end

  local function selectAll(): boolean
    return replace(allTargets())
  end

  local function add(target: Target): boolean
    if selected(target) then
      return true
    end
    local nextMembers = table.clone(members)
    nextMembers[#nextMembers + 1] = target
    return replace(nextMembers)
  end

  local function remove(target: Target): boolean
    local index = table.find(members, target)
    if index == nil then
      return false
    end
    local nextMembers: { Target } = {}
    for position, member in members do
      if position ~= index and eligible(member, #members > 1) then
        nextMembers[#nextMembers + 1] = member
      end
    end
    return replace(nextMembers)
  end

  local function toggle(target: Target): boolean
    return if selected(target) then remove(target) else add(target)
  end

  local function toggleReason(target: Target): string?
    if selected(target) then
      return nil
    elseif not eligible(target, false) then
      return 'This panel cannot be selected.'
    elseif #members > 0 then
      if target.transformLocked then
        return 'The transform lock is on.'
      end
      for _, member in members do
        if member.transformLocked then
          return 'A selected panel is transform-locked.'
        end
      end
    end
    return nil
  end

  local function click(surface: Surface?, additive: boolean): ()
    if
      not context:active() or not bound:applies(if additive then 'toggle-panel' else 'select-panel', 'keyboardMouse')
    then
      return
    end
    if surface then
      local target = forSurface(surface)
      if target then
        if additive or mode then
          toggle(target)
        else
          select(target)
        end
      end
    elseif not additive then
      clear()
    end
  end

  local function setMode(enabled: boolean): ()
    assert(type(enabled) == 'boolean', 'selection: setMode takes a boolean')
    if not context:active() or mode == enabled then
      return
    end
    mode = enabled
    modeRevision += 1
    bound:hold('selecting-panels', if mode then bindings.METHODS else {})
    modeChanged:each('selection: mode listener', function(run: () -> ()): ()
      run()
    end)
  end

  bound = registrations.connect(context, 'selection/bindings', {
    {
      name = 'select-panel',
      title = 'Select',
      offered = function(): boolean
        return service:under 'mouse' ~= nil
      end,
      description = 'Selects the panel under the cursor, or clears the selection over empty space.',
      context = 'always',
      subject = 'panel',
      keyboardMouse = {
        inputs = { { kind = 'mouse', controls = { 'primary' }, modifiers = { 'lunette' }, gestures = { 'tap' } } },
      },
    },
    {
      name = 'toggle-panel',
      title = 'Toggle in the selection',
      offered = function(): boolean
        return #members > 0 and service:under 'mouse' ~= nil
      end,
      description = 'Adds or removes the panel under the cursor.',
      context = 'always',
      subject = 'panel',
      keyboardMouse = {
        inputs = {
          { kind = 'mouse', controls = { 'primary' }, modifiers = { 'lunette', 'shift' }, gestures = { 'tap' } },
        },
      },
    },
    {
      name = 'mode-press',
      title = 'Select or deselect',
      description = 'Adds or removes the panel under the pointer without delivering input to it.',
      context = 'selecting-panels',
      subject = 'panel',
      keyboardMouse = {
        label = 'Primary click',
        inputs = {
          {
            kind = 'mouse',
            controls = { 'primary' },
            gestures = { 'tap' },
            surfaces = { 'content', 'titlebar', 'frame-edge' },
          },
        },
      },
      controllers = {
        label = 'Trigger on a panel',
        inputs = {
          {
            kind = 'controller',
            controls = { 'trigger' },
            gestures = { 'tap' },
            surfaces = { 'content', 'titlebar', 'frame-edge' },
          },
        },
      },
      hands = {
        label = 'Pinch on a panel',
        inputs = {
          {
            kind = 'hand',
            controls = { 'pinch' },
            gestures = { 'tap' },
            surfaces = { 'content', 'titlebar', 'frame-edge' },
          },
        },
      },
    },
    {
      name = 'adjust',
      title = 'Adjust precisely',
      description = 'Selects the panel under the cursor, or takes the selected panel over empty space, and opens its '
        .. 'Settings popup. Pressing it again closes the popup and clears the selection.',
      context = 'always',
      subject = 'panel',
      offered = function(): boolean
        return adjustable() ~= nil
      end,
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'e' }, modifiers = { 'lunette' } } } },
      run = function(_press: bindings.Press): ()
        toggleAdjust()
      end,
    },
    {
      name = 'all',
      title = 'Select all',
      description = 'Selects every visible movable panel that is not transform-locked.',
      context = 'always',
      subject = 'panel',
      -- Over a panel with nothing selected, the user is working on that panel.
      offered = function(): boolean
        return #members > 0 or service:under 'mouse' == nil
      end,
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'a' }, modifiers = { 'lunette' } } } },
      run = function(_press: bindings.Press): ()
        selectAll()
      end,
    },
    {
      name = 'none',
      title = 'Select none',
      description = 'Clears the selection.',
      context = 'always',
      subject = 'panel',
      offered = function(): boolean
        return #members > 0
      end,
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'a' }, modifiers = { 'lunette', 'shift' } } } },
      run = function(_press: bindings.Press): ()
        clear()
      end,
    },
  })

  service:suppressPointing(context, function(surface: Surface): boolean
    return mode and forSurface(surface) ~= nil
  end)
  service:onEdge(context, {
    run = function(pointer: interaction.Pointer, _input: interaction.Input, edge: interaction.Edge): ()
      if not mode or edge.grip or not edge.primary then
        return
      end
      local target = forSurface(edge.surface)
      if target == nil then
        return
      end
      -- Super-primary still uses the grab dead zone, including in Select panels mode.
      if pointer.kind == 'mouse' then
        local held = bound:modifiers()
        if (held and held[bound:modifier()]) or (not held and (frames:isKeyDown 'lgui' or frames:isKeyDown 'rgui')) then
          return
        end
      end
      local method: bindings.Method = if pointer.kind == 'mouse'
        then 'keyboardMouse'
        elseif pointer.kind == 'hand' then 'hands'
        else 'controllers'
      if not bound:applies('mode-press', method) then
        return
      end
      local revision = modeRevision
      edge.trackPrimary(function(sample: interaction.Input): boolean
        if not mode or modeRevision ~= revision then
          return false
        elseif sample.buttons.left then
          return true
        end
        if forSurface(edge.surface) == target then
          toggle(target)
        end
        return false
      end)
    end,
  })

  local function blockKeys(): boolean?
    local connection = if mode then focused() else nil
    if connection == nil then
      return nil
    end
    local surface = connection.service:focusedSurface()
    if surface then
      return if forSurface(surface) then true else nil
    end
    local sink = connection.service:focusedSink()
    local native = if sink then nativePanels() else nil
    if native then
      for _, panel in native.service:all() do
        if not panel.dead and not panel.hidden and panel:sink() == sink then
          return true
        end
      end
    end
    return nil
  end
  frames:onKey(context, { phase = 'delivery', order = -100, run = blockKeys })
  frames:onText(context, { phase = 'delivery', order = -100, run = blockKeys })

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

  local published: contract.Service = {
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
    add = function(_self: contract.Service, target: Target): boolean
      return add(checked(target, 'add'))
    end,
    remove = function(_self: contract.Service, target: Target): boolean
      return remove(checked(target, 'remove'))
    end,
    forSurface = function(_self: contract.Service, surface: Surface): Target?
      return forSurface(surface)
    end,
    allTargets = function(_self: contract.Service): { read [number]: Target }
      return table.freeze(allTargets())
    end,
    selectAll = function(_self: contract.Service): boolean
      return selectAll()
    end,
    toggle = function(_self: contract.Service, target: Target): boolean
      return toggle(checked(target, 'toggle'))
    end,
    toggleReason = function(_self: contract.Service, target: Target): string?
      return toggleReason(checked(target, 'toggleReason'))
    end,
    click = function(_self: contract.Service, surface: Surface?, additive: boolean): ()
      click(surface, additive)
    end,
    mode = function(_self: contract.Service): boolean
      return context:active() and mode
    end,
    setMode = function(_self: contract.Service, enabled: boolean): ()
      setMode(enabled)
    end,
    onModeChanged = function(
      _self: contract.Service,
      owner: contract.Owner,
      listener: contract.Listener
    ): plugin.Effect
      context:checkOwner(owner)
      listeners.check('selection onModeChanged', listener)
      return modeChanged:add(owner, listener.run)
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
  context:child(panelActions(published, adjust))
  return published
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
