-- Provides the UI toolkit host: panels with mount points, element kinds and visuals, layout, routing, and drawing.

local plugin = require '@lunette-plugin'
local uiHost = require '@lunette-contracts/ui-host'
local frame = require '@lunette-contracts/frame'
local surfaces = require '@lunette-contracts/surfaces'
local focusContract = require '@lunette-contracts/focus'
local interaction = require '@lunette-contracts/interaction'
local keys = require '@lunette-contracts/keys'
local vocabulary = require '@lunette-contracts/vocabulary'
local inspection = require '@lunette-contracts/inspection'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local themeContract = require '@lunette-contracts/theme'
local selection = require '@lunette-contracts/selection'
local panelOutline = require '@lunette-plugins/graphics/panel-outline'
local geometry = require '@lunette-plugins/graphics/rounded-geometry'
local config = require '@self/config'
local records = require '@self/private/records'
local registry = require '@self/private/registry'
local tree = require '@self/private/tree'
local layout = require '@self/private/layout'
local input = require '@self/private/input'
local touch = require '@self/private/touch'
local overlay = require '@self/private/overlay'
local presentation = require '@self/private/presentation'
local traversal = require '@self/private/traversal'
local chord = require '@self/private/chord'
local motion = require '@self/private/motion'
local semantics = require '@self/private/semantics'
local panels = require '@self/private/panel'
local outlets = require '@self/private/outlets'
local placements = require '@self/private/placements'
local pack = require '@self/private/rendering/pack'
local renderer = require '@self/private/rendering/renderer'
local shape = require '@self/private/shape'
local poke = require '@self/private/poke'
local listeners = require '@lunette-plugins/registration/listeners'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local passState = require '@lunette-plugins/graphics/pass-state'
local bindings = require '@lunette-contracts/bindings'
local laser = require '@lunette-contracts/laser'
local registrations = require '@lunette-plugins/input/binding-registrations'

export type Config = config.Config
export type Settings = config.Settings

-- Traversal's controller inputs apply only while the hand's ray points at no surface.
local function traversalInputs(traversing: boolean, label: string, input: bindings.ControllerInput): bindings.Inputs?
  return if traversing then { label = label, inputs = { input } } else nil
end

-- The bindings the host acts on. Its focus route receives the traversal keys, and it reads the controllers itself.
local function bindingSpecs(settings: Settings): { bindings.Spec }
  local traversing = settings.controllerTraversal
  local specs: { bindings.Spec } = {
    {
      name = 'activate',
      title = 'Activate',
      description = 'Activates or engages the focused control.',
      context = 'focused-control',
      keyboardMouse = {
        label = 'Enter, Space, or keypad Enter',
        inputs = { { kind = 'key', controls = { 'return', 'space', 'kpenter' } } },
      },
      controllers = traversalInputs(
        traversing,
        'Lower face button',
        { kind = 'controller', controls = { 'lower-face' }, surfaces = { 'empty' } }
      ),
    },
    {
      name = 'dismiss',
      title = 'Back out',
      description = 'Releases an engaged control, closes the innermost overlay, or clears focus.',
      context = 'focused-control',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'escape' } } } },
      controllers = traversalInputs(
        traversing,
        'Upper face button',
        { kind = 'controller', controls = { 'upper-face' }, surfaces = { 'empty' } }
      ),
    },
    {
      name = 'move-focus',
      title = 'Move between controls',
      description = 'Moves focus to the nearest control in a direction.',
      context = 'focused-control',
      keyboardMouse = {
        label = 'Arrow keys',
        inputs = { { kind = 'key', controls = { 'up', 'down', 'left', 'right' } } },
      },
      controllers = traversalInputs(traversing, 'Thumbstick in a direction', {
        kind = 'controller',
        controls = { 'thumbstick-up', 'thumbstick-down', 'thumbstick-left', 'thumbstick-right' },
        surfaces = { 'empty' },
      }),
    },
    {
      name = 'next-control',
      title = 'Next control',
      description = 'Moves focus to the next control, or to the previous one.',
      context = 'focused-control',
      keyboardMouse = {
        label = 'Tab, or Shift+Tab for the previous one',
        inputs = {
          { kind = 'key', controls = { 'tab' } },
          { kind = 'key', controls = { 'tab' }, modifiers = { 'shift' } },
        },
      },
    },
  }
  if settings.appearanceChord then
    local appearance: bindings.Spec = {
      name = 'default-appearance',
      title = 'Default appearance',
      description = 'Switches default appearance on or off.',
      context = 'always',
      controllers = {
        label = `Hold both thumbstick presses for {bindings.DEFAULT_APPEARANCE_HOLD} seconds`,
        inputs = { bindings.DEFAULT_APPEARANCE },
      },
      recovery = true,
    }
    table.insert(specs, 1, appearance)
  end
  return specs
end

local HANDS: { 'left' | 'right' } = { 'left', 'right' }

type Live = {
  record: records.Panel,
  surface: vocabulary.Surface,
  -- The creation options of a top-level panel; an overlay panel has none and no public handle.
  options: uiHost.PanelOptions?,
  packed: pack.Packed,
  selectionOutline: panelOutline.Cache?,
  -- What an error in the panel's draw is reported under.
  label: string,
}

local function build(context: plugin.Context, settings: Settings): uiHost.Service
  local frameService = context:require(frame.capability)
  local surfaceService = context:require(surfaces.capability)
  local focusService = context:require(focusContract.capability)
  local interactionService = context:require(interaction.capability)
  local traverse: traversal.Traversal
  local themeService = context:require(themeContract.capability)
  local selectionOf = plugin.connectOptional(context, 'ui-host/selection-outline', selection.capability)
  local current = themeService:current()
  local kinds = registry.new(context)
  local contributions = outlets.new()
  local router = input.new()
  local touching = touch.new()
  local live: { Live } = {}
  local access: uiHost.AccessibilityOptions = {}
  local recordsOf: { [uiHost.Panel]: records.Panel } = setmetatable({}, { __mode = 'k' }) :: any
  local reportedMissing: { [string]: boolean } = {}
  local held = chord.new()
  local bound = registrations.connect(context, 'ui-host/bindings', bindingSpecs(settings))
  local laserService = plugin.connectOptional(context, 'ui-host/laser', laser.capability)
  local controllers: traversal.Controllers = {
    face = function(hand: 'left' | 'right', role: 'lower' | 'upper'): boolean
      local connection = laserService()
      return connection ~= nil and connection.service:faceButton(hand, role)
    end,
    applies = function(binding: string): boolean
      return bound:applies(binding, 'controllers')
    end,
    free = function(hand: 'left' | 'right'): boolean
      local connection = laserService()
      if not connection then
        return true
      end
      local service = connection.service
      for _, other in HANDS do
        local pointer = service:pointer(other)
        if pointer and pointer.session ~= nil then
          return false
        end
      end
      local pointer = service:pointer(hand)
      return pointer == nil or pointer.hovered == nil
    end,
  }
  local panelAdded = listeners.new<<(uiHost.Panel, uiHost.PanelOptions) -> ()>>(context)
  local panelRemoved = listeners.new<<(uiHost.Panel, uiHost.RemovalReason) -> ()>>(context)
  local panelOpened = listeners.new<<(uiHost.Panel) -> ()>>(context)
  local propertiesChanged = listeners.new<<(uiHost.Panel) -> ()>>(context)
  local resources: renderer.Resources? = nil
  local releaseResources: (() -> ())? = nil
  -- Panels are posed in the workspace frame; rays, fingertips, the head, and drawing are in runtime space.
  local workspace = workspaceFrame.follow(context, 'ui-host/workspace-frame')

  local env: records.Environment
  local provider: panels.Provider
  env = {
    kind = function(name: string): records.Kind
      local kind = registry.kind(kinds, name)
      if kind == kinds.missing and not reportedMissing[name] then
        reportedMissing[name] = true
        protected.call('ui: element kinds', function(): ()
          error(`the kind {name} is not registered`, 0)
        end)
      end
      return kind
    end,
    theme = function(): uiHost.Theme
      return current
    end,
    workspaceFrame = function(): Mat4
      return workspace:shared()
    end,
    protect = protected.call,
    carried = function(from: records.Node, to: records.Node): ()
      input.carried(router, from, to)
    end,
    removed = function(_panel: records.Panel, node: records.Node): ()
      input.removed(router, node)
      placements.removed(contributions, env, node)
    end,
    outlet = function(_panel: records.Panel, node: records.Node): ({ uiHost.Element }, { string })
      return placements.children(contributions, env, node)
    end,
    dispatch = function(node: records.Node, event: uiHost.Event): boolean
      return input.dispatch(env, node, event)
    end,
    portal = function(_panel: records.Panel, node: records.Node): ()
      overlay.render(provider, node)
    end,
    unportal = function(node: records.Node): ()
      overlay.close(provider, node)
    end,
    -- A press outside an overlay's chain asks the portal to close through its onDismiss callback.
    haptics = function(): boolean
      return access.haptics ~= false
    end,
    pulse = function(node: records.Node, event: 'detent'): ()
      if access.haptics ~= false then
        input.pulse(router, node, event)
      end
    end,
    blocked = function(target: records.Panel): boolean
      local panels: { records.Panel } = {}
      for _, entry in live do
        panels[#panels + 1] = entry.record
      end
      return presentation.blocked(target, panels)
    end,
    focusNode = function(node: records.Node, visible: boolean): boolean
      return traversal.focusNode(traverse, node, visible)
    end,
    blurNode = function(node: records.Node): ()
      traversal.blurNode(traverse, node)
    end,
    pressed = function(pressedPanel: records.Panel, node: records.Node?, method: vocabulary.InteractorKind): ()
      traversal.pressed(traverse, method)
      for _, entry in table.clone(live) do
        local relation = entry.record.overlay
        -- Another panel's overlay may hold the field that an input method types into.
        local kept = pressedPanel.inputMethod and presentation.owner(entry.record) ~= pressedPanel
        if
          relation
          and not entry.record.dead
          and not kept
          and not overlay.contains(entry.record, pressedPanel, node)
        then
          relation.portal.handle:emit 'onDismiss'
        end
      end
    end,
    changed = function(record: records.Panel): ()
      local handle = record.handle
      if not handle or record.dead then
        return
      end
      propertiesChanged:each('ui: properties listener', function(listener: (uiHost.Panel) -> ())
        listener(handle)
      end)
    end,
    -- The input lock cancels content only. A lockFree header keeps its capture, so its Settings control stays usable.
    cancelContent = function(record: records.Panel): ()
      input.cancelContent(router, env, record, function(node: records.Node): boolean
        return not input.lockFree(node)
      end)
      if record.focused and not input.lockFree(record.focused) then
        env.blurNode(record.focused)
      end
      for name, hand in touching.hands do
        if hand.panel == record then
          poke.reset(hand)
          touching.markers[name] = nil
        end
      end
    end,
  }

  local hiders = 0
  local function suppress(record: records.Panel): ()
    record.suppressed = next(record.hiders) ~= nil or (hiders > 0 and not record.essential)
  end

  local function visibilityChanged(rememberFocus: boolean?): ()
    local withdrawn: { records.Panel } = {}
    -- Parents are offered before their attachments. Publish the entire visibility change before invoking callbacks.
    for _, entry in live do
      local record, surface = entry.record, entry.surface
      local wasShown = not surface.dead
      record.sync()
      if wasShown and surface.dead then
        withdrawn[#withdrawn + 1] = record
      end
    end
    for _, record in withdrawn do
      if not motion.shown(record) then
        traversal.withdraw(traverse, record, rememberFocus)
        input.cancelContent(router, env, record, function(_node: records.Node): boolean
          return true
        end)
        for name, hand in touching.hands do
          if hand.panel == record then
            poke.reset(hand)
            touching.markers[name] = nil
          end
        end
      end
    end
  end

  local function opened(handle: uiHost.Panel): ()
    panelOpened:each('ui: panel opened listener', function(listener: (uiHost.Panel) -> ()): ()
      if not handle.dead then
        listener(handle)
      end
    end)
  end

  local noHide: plugin.Effect = table.freeze { dispose = function(_self: plugin.Effect): () end }

  provider = {
    env = env,
    router = router,
    offer = function(record: records.Panel, surface: vocabulary.Surface): ()
      table.insert(live, {
        record = record,
        surface = surface,
        options = record.options,
        packed = pack.new(),
        label = `ui: panel '{record.name}' draw`,
      })
      suppress(record)
      record.sync()
    end,
    opened = opened,
    visibilityChanged = function(_record: records.Panel): ()
      visibilityChanged()
    end,
    resolve = function(handle: uiHost.Panel): records.Panel
      return assert(recordsOf[handle], 'ui: the panel was not made by this host')
    end,
    surfaceOf = function(record: records.Panel): vocabulary.Surface?
      for _, entry in live do
        if entry.record == record then
          return entry.surface
        end
      end
      return nil
    end,
    changed = function(record: records.Panel): ()
      env.changed(record)
    end,
    cancelContent = function(record: records.Panel): ()
      env.cancelContent(record)
    end,
    follow = function(record: records.Panel): boolean
      return traversal.follow(traverse, record)
    end,
    takeKeys = function(record: records.Panel): boolean
      return traversal.takeKeys(traverse, record)
    end,
    withdraw = function(record: records.Panel): ()
      traversal.withdraw(traverse, record)
    end,
    release = function(record: records.Panel, reason: uiHost.RemovalReason): ()
      traversal.release(record)
      for index, entry in live do
        if entry.record == record then
          panelOutline.release(entry.selectionOutline)
          renderer.release(entry.packed)
          table.remove(live, index)
          break
        end
      end
      for _, effect in table.clone(record.hiders) do
        effect:dispose()
      end
      local ownership = record.ownership
      record.ownership = nil
      if ownership then
        ownership:dispose()
      end
      local handle = record.handle
      if handle then
        panelRemoved:each(
          'ui: panel removed listener',
          function(listener: (uiHost.Panel, uiHost.RemovalReason) -> ()): ()
            listener(handle, reason)
          end
        )
      end
    end,
  }

  traverse = traversal.new(context, focusService, env, function(): { records.Panel }
    local list: { records.Panel } = {}
    for _, entry in live do
      list[#list + 1] = entry.record
    end
    return list
  end)

  -- A press on a window, another plugin's surface, or nothing dismisses every overlay; presses on host panels are
  -- judged against each overlay's chain as they are routed.
  interactionService:onPress(context, {
    run = function(target: vocabulary.Surface?): ()
      for _, entry in live do
        if entry.surface == target then
          return
        end
      end
      for _, entry in table.clone(live) do
        local relation = entry.record.overlay
        if relation and not entry.record.dead and not entry.record.closing then
          relation.portal.handle:emit 'onDismiss'
        end
      end
    end,
  })

  surfaceService:offer(context, {
    name = 'ui-host',
    list = function(): { vocabulary.Surface }
      local list: { vocabulary.Surface } = {}
      for _, entry in live do
        local relation = entry.record.overlay
        if motion.shown(entry.record) and entry.record.width > 0 and (relation == nil or relation.hit) then
          list[#list + 1] = entry.surface
        end
      end
      return list
    end,
  })

  context:effect(function(): () -> ()
    return function(): ()
      for _, entry in table.clone(live) do
        panels.destroy(provider, entry.record, 'owner-ended')
      end
      panelAdded:clear()
      panelRemoved:clear()
      panelOpened:clear()
      propertiesChanged:clear()
      if releaseResources then
        releaseResources()
        releaseResources, resources = nil, nil
      end
    end
  end)

  -- Marks every node of every panel for restyling, re-expansion, and redrawing at the next commit.
  local function livePanels(): { records.Panel }
    local list: { records.Panel } = {}
    for _, entry in live do
      list[#list + 1] = entry.record
    end
    return list
  end

  local function invalidateAll(): ()
    for _, entry in live do
      tree.invalidate(entry.record)
    end
  end

  -- Default appearance draws with the base theme; the accessibility settings apply in either appearance.
  local function retheme(): ()
    current = if kinds.defaultAppearance then themeService:base() else themeService:current()
    invalidateAll()
  end
  themeService:onChanged(context, { run = retheme })

  local function setDefaultAppearance(on: boolean): ()
    if kinds.defaultAppearance ~= on then
      kinds.defaultAppearance = on
      retheme()
    end
  end

  -- How far ahead of the head a panel opens that does not say where.
  local function opening(record: records.Panel, head: presentation.Head): number
    local shared = workspace:shared()
    local x, y, z = shared:mul(head.position.x, head.position.y, head.position.z)
    local dx, dy, dz = shared:mul(head.forward.x, head.forward.y, head.forward.z, 0)
    return presentation.opening(
      surfaceService:all(),
      record.surface,
      vector.pack(x, y, z),
      vector.normalize(vector.pack(dx, dy, dz)),
      settings.distance
    )
  end

  frameService:onUpdate(context, {
    phase = 'scene',
    order = -100,
    run = function(dt: number): ()
      -- Overlays opened during this loop are appended to the list and committed after their openers.
      -- An external attachment target can change independently of the host.
      visibilityChanged()
      local head = presentation.head(workspace:shared())
      local faded: { records.Panel } = {}
      local index = 1
      while index <= #live do
        local entry = live[index]
        presentation.place(entry.record, head, dt, current, opening)
        panels.commit(provider, entry.record)
        overlay.place(provider, entry.record)
        -- Reduced motion snaps every channel to its target.
        local record = entry.record
        if motion.panel(record, dt, if access.reducedMotion then 0 else current.motion.crisp) then
          -- An owner's fade crosses the opacity that takes input, so the surface republishes whether it is live.
          record.sync()
        end
        if record.closing and (record.fade == nil or record.fade.value <= 0.02) then
          table.insert(faded, record)
        end
        index += 1
      end
      for _, record in faded do
        panels.destroy(provider, record)
      end
      -- The controller traversal bindings apply while a hand is free to traverse, so they do not shadow the laser's
      -- bindings of the same controls while both rays point or manipulate.
      local focusedMethods: { bindings.Method } = {}
      if traversal.active(traverse) ~= nil then
        focusedMethods[1] = 'keyboardMouse'
        if settings.controllerTraversal and (controllers.free 'left' or controllers.free 'right') then
          focusedMethods[2] = 'controllers'
        end
      end
      bound:hold('focused-control', focusedMethods)
      if settings.controllerTraversal then
        traversal.controllers(traverse, controllers)
      end
      if settings.appearanceChord then
        local left, right = chord.read()
        if chord.step(held, left, right, dt) and bound:applies('default-appearance', 'controllers') then
          setDefaultAppearance(not kinds.defaultAppearance)
        end
      end
    end,
  })

  frameService:onKey(context, {
    phase = 'binding',
    order = -1000000,
    run = function(_event: frame.HostKeyEvent): boolean?
      traversal.typed(traverse)
      return nil
    end,
  })

  if settings.touch then
    frameService:onUpdate(context, {
      phase = 'pointing',
      order = 100,
      run = function(dt: number): ()
        local panels: { records.Panel } = {}
        for _, entry in live do
          if not interactionService:pointingSuppressed(entry.surface) then
            panels[#panels + 1] = entry.record
          end
        end
        touch.update(touching, panels, env, router, dt, function(hand: 'left' | 'right', near: boolean): ()
          interactionService:reportNear(context, hand, near)
        end)
      end,
    })
  end

  local function visualsOf(name: string): { uiHost.Visual }
    return registry.visuals(kinds, name)
  end

  local function clearSelection(entry: Live): ()
    local held = entry.selectionOutline
    entry.selectionOutline = nil
    panelOutline.release(held)
  end

  local function drawSelection(entry: Live, pass: Pass, selected: { [vocabulary.Surface]: boolean }): ()
    if not entry.surface.selectable or not selected[entry.surface] then
      clearSelection(entry)
      return
    end
    local record = entry.record
    local opacity = record.opacity.value * (if record.fade then record.fade.value else 1)
    local x, y, z = workspace:shared():mul(record.pose:getPosition())
    entry.selectionOutline = panelOutline.draw(pass, entry.selectionOutline, shape.surface(record), {
      bounds = { x = 0, y = 0, width = record.width, height = record.height },
      profile = geometry.uniform(current.radii.panel),
      margin = 0,
      elevation = 0,
    }, entry.packed.centre, vector.pack(x, y, z), current.colors, math.clamp(opacity, 0, 1))
  end

  local function drawPanel(
    entry: Live,
    pass: Pass,
    held: renderer.Resources,
    drawn: { records.Panel },
    selected: { [vocabulary.Surface]: boolean }
  ): ()
    local record, packed = entry.record, entry.packed
    -- A grab can move the target during pointing, after its attachment was placed for hit testing.
    if record.presentation == 'attach' and not presentation.attach(record, current) then
      return
    end
    layout.place(record)
    if pack.refresh(packed, record, env, visualsOf, held.glyphs, held.epoch) then
      renderer.forget(packed)
    end
    packed.count = packed.own
    for _, marker in touching.markers do
      if marker.panel == record then
        pack.marker(packed, marker.x, marker.y, marker.surface, marker.depth, current)
      end
    end
    renderer.draw(held, pass, record, packed, current, presentation.blocked(record, drawn), protected.call)
    drawSelection(entry, pass, selected)
  end

  local function acquired(): renderer.Resources
    if not resources then
      -- A glyph the atlas cannot generate draws nothing and is reported once.
      resources, releaseResources = renderer.acquire(function(failure: string): ()
        protected.call('ui: glyph atlas', function(): ()
          error(failure, 0)
        end)
      end)
    end
    return assert(resources)
  end

  -- Draws a panel at a transform of its centre in pass coordinates, and answers whether it drew.
  local function drawElsewhere(entry: Live, pass: Pass, centre: Mat4, opacity: number): boolean
    local record, packed = entry.record, entry.packed
    if record.closing or not record.visible or not record.root or record.width <= 0 or record.height <= 0 then
      return false
    end
    local held = acquired()
    return protected.call(entry.label, function(): ()
      layout.place(record)
      if pack.refresh(packed, record, env, visualsOf, held.glyphs, held.epoch) then
        renderer.forget(packed)
      end
      packed.count = packed.own
      passState.withRestore(pass, function(): ()
        -- The packed drawing places itself at the panel's own pose, which this takes back out.
        pass:transform(lovr.math.mat4(centre):mul(lovr.math.mat4(record.pose):invert()))
        renderer.draw(held, pass, record, packed, current, false, protected.call, opacity)
      end)
    end)
  end

  frameService:onDraw(context, {
    phase = 'scene',
    order = 50,
    run = function(pass: Pass): ()
      if #live == 0 then
        return
      end
      local held = acquired()
      local selected: { [vocabulary.Surface]: boolean } = {}
      local connection = selectionOf()
      if connection then
        for _, target in connection.service:targets() do
          if target.surface then
            selected[target.surface] = true
          end
        end
      end
      renderer.beginFrame(held)
      passState.withRestore(pass, function(): ()
        pass:transform(workspace:shared())
        local drawn: { records.Panel } = {}
        for _, entry in live do
          drawn[#drawn + 1] = entry.record
        end
        for _, entry in live do
          local record = entry.record
          if motion.drawn(record) and record.root and record.width > 0 and record.height > 0 then
            protected.call(entry.label, drawPanel, entry, pass, held, drawn, selected)
          else
            clearSelection(entry)
          end
        end
      end)
      renderer.endFrame(held)
    end,
  })

  local service: uiHost.Service
  service = {
    newPanel = function(_self: uiHost.Service, owner: plugin.Owner, options: uiHost.PanelOptions): uiHost.Panel
      context:checkOwner(owner)
      assert(type(options) == 'table', 'ui: panel options are a table')
      local key = options.persistenceKey
      assert(key == nil or (type(key) == 'string' and key ~= ''), 'ui: a persistence key is a non-empty string')
      assert(
        options.workspaceExcluded == nil or type(options.workspaceExcluded) == 'boolean',
        'ui: workspace exclusion is a boolean'
      )
      local reason = options.openReason
      assert(reason == nil or reason == 'explicit' or reason == 'restore', 'ui: an open reason is explicit or restore')
      local entryId = if key then assert(plugin.ownerEntry(owner), 'ui: a persisted panel has a creator entry') else nil
      local scopedKey = if entryId then `{#entryId}:{entryId}{key}` else nil
      for _, entry in live do
        local other = entry.record.handle
        if other and not other.dead then
          assert(other.name ~= options.name, `ui: the panel name '{options.name}' is in use`)
          assert(scopedKey == nil or other.persistenceKey ~= scopedKey, `ui: the persistence key '{key}' is in use`)
        end
      end
      options = table.freeze(table.clone(options))
      local record, handle = panels.new(provider, owner, options, scopedKey)
      recordsOf[handle] = record
      -- Placements saved before placement memory existed still open a panel where it was left; placement memory
      -- replaces them once the panel is next dropped.
      local saved = record.remembered and settings.placed[record.name]
      if saved then
        local rotation = saved.rotation
        local angle, ax, ay, az = rotation[1], rotation[2], rotation[3], rotation[4]
        record.pose:set(lovr.math.mat4():translate(saved.position):rotate(angle, ax, ay, az))
        record.placeAhead = nil
      end
      record.ownership = context:acquire(owner, function(): () -> ()
        return function(): ()
          panels.destroy(provider, record, 'owner-ended')
        end
      end)
      panelAdded:each('ui: panel added listener', function(listener: (uiHost.Panel, uiHost.PanelOptions) -> ())
        listener(handle, options)
      end)
      if not handle.dead and reason ~= 'restore' then
        opened(handle)
      end
      return handle
    end,
    panels = function(_self: uiHost.Service): { uiHost.PanelEntry }
      local result: { uiHost.PanelEntry } = {}
      for _, entry in live do
        local handle, options = entry.record.handle, entry.record.options
        if handle and options and not entry.record.dead then
          result[#result + 1] = { panel = handle, options = options }
        end
      end
      return result
    end,
    onPanelAdded = function(
      _self: uiHost.Service,
      owner: plugin.Owner,
      listener: uiHost.PanelAddedListener
    ): plugin.Effect
      context:checkOwner(owner)
      assert(
        type(listener) == 'table' and type(listener.run) == 'function',
        'ui: a panel-added listener has a run function'
      )
      return panelAdded:add(owner, listener.run)
    end,
    onPanelRemoved = function(
      _self: uiHost.Service,
      owner: plugin.Owner,
      listener: uiHost.PanelRemovedListener
    ): plugin.Effect
      listeners.check('ui: panel removed listener', listener)
      return panelRemoved:add(owner, listener.run)
    end,
    onPanelOpened = function(
      _self: uiHost.Service,
      owner: plugin.Owner,
      listener: uiHost.PanelOpenedListener
    ): plugin.Effect
      listeners.check('ui: panel opened listener', listener)
      return panelOpened:add(owner, listener.run)
    end,
    setPanelHidden = function(
      _self: uiHost.Service,
      owner: plugin.Owner,
      handle: uiHost.Panel,
      hidden: boolean
    ): plugin.Effect
      context:checkOwner(owner)
      assert(type(hidden) == 'boolean', 'ui: panel hiding is a boolean')
      local record = provider.resolve(handle)
      local held = record.hiders[owner]
      if not hidden then
        if held then
          held:dispose()
        end
        return noHide
      end
      if held or record.dead then
        return held or noHide
      end
      local effect = context:acquire(owner, function(): () -> ()
        return function(): ()
          record.hiders[owner] = nil
          if not record.dead then
            suppress(record)
            visibilityChanged()
          end
        end
      end)
      record.hiders[owner] = effect
      suppress(record)
      visibilityChanged(true)
      return effect
    end,
    hideSurface = function(self: uiHost.Service, owner: plugin.Owner, surface: vocabulary.Surface): plugin.Effect?
      context:checkOwner(owner)
      for _, entry in live do
        local handle = entry.record.handle
        if entry.surface == surface and handle and not entry.record.dead then
          return self:setPanelHidden(owner, handle, true)
        end
      end
      return nil
    end,
    drawAt = function(
      _self: uiHost.Service,
      surface: vocabulary.Surface,
      pass: Pass,
      pose: Mat4,
      scale: number,
      opacity: number
    ): boolean
      assert(vocabulary.positiveSize(scale), 'ui: drawAt takes a positive finite scale')
      assert(type(opacity) == 'number' and opacity >= 0 and opacity <= 1, 'ui: drawAt takes an opacity from 0 to 1')
      if opacity == 0 or not context:active() then
        return false
      end
      local centre = lovr.math.mat4(pose):scale(scale, scale, scale)
      local drew = false
      for _, entry in live do
        local record = entry.record
        if record.dead then
          continue
        elseif entry.surface == surface then
          drew = drawElsewhere(entry, pass, centre, opacity) or drew
        elseif record.target == surface then
          local hung = lovr.math.mat4()
          presentation.hang(record, surface, centre, current, hung)
          drew = drawElsewhere(entry, pass, hung, opacity) or drew
        end
      end
      return drew
    end,
    onPropertiesChanged = function(
      _self: uiHost.Service,
      owner: plugin.Owner,
      listener: uiHost.PropertiesChangedListener
    ): plugin.Effect
      context:checkOwner(owner)
      assert(
        type(listener) == 'table' and type(listener.run) == 'function',
        'ui: a properties listener has a run function'
      )
      return propertiesChanged:add(owner, listener.run)
    end,
    hidePanels = function(_self: uiHost.Service, owner: plugin.Owner): plugin.Effect
      context:checkOwner(owner)
      local function apply(): ()
        for _, entry in live do
          suppress(entry.record)
        end
        visibilityChanged()
      end
      return context:acquire(owner, function(): () -> ()
        hiders += 1
        apply()
        return function(): ()
          hiders -= 1
          apply()
        end
      end)
    end,
    registerKind = function(
      _self: uiHost.Service,
      owner: plugin.Owner,
      registration: uiHost.KindRegistration
    ): uiHost.Constructor
      context:checkOwner(owner)
      registry.validate(registration)
      context:acquire(owner, function(): () -> ()
        local remove, skipped = registry.addKind(kinds, owner, registration)
        for _, failure in skipped do
          protected.call(`ui: override of {registration.name}`, function(): ()
            error(failure.message, 0)
          end)
        end
        reportedMissing[registration.name] = nil
        invalidateAll()
        return function(): ()
          remove()
          invalidateAll()
        end
      end)
      local name = registration.name
      return function(props: { [any]: any }?): uiHost.Element
        return uiHost.element(name, props)
      end
    end,
    registerVisual = function(
      _self: uiHost.Service,
      owner: plugin.Owner,
      name: string,
      visual: uiHost.Visual
    ): plugin.Effect
      context:checkOwner(owner)
      return context:acquire(owner, function(): () -> ()
        local remove = registry.addVisual(kinds, owner, name, visual)
        invalidateAll()
        return function(): ()
          remove()
          invalidateAll()
        end
      end)
    end,
    overrideKind = function(
      _self: uiHost.Service,
      owner: plugin.Owner,
      name: string,
      registration: uiHost.KindRegistration
    ): plugin.Effect
      context:checkOwner(owner)
      registry.validate(registration)
      return context:acquire(owner, function(): () -> ()
        local remove = registry.overrideKind(kinds, owner, name, registration)
        invalidateAll()
        return function(): ()
          remove()
          invalidateAll()
        end
      end)
    end,
    contribute = function(
      _self: uiHost.Service,
      owner: plugin.Owner,
      outlet: uiHost.Outlet<any>,
      contribution: uiHost.Contribution
    ): plugin.Effect
      context:checkOwner(owner)
      local version = outlets.prepare(contributions, outlet, contribution)
      local bind = contribution.bind
      return context:acquire(owner, function(): () -> ()
        local record, remove = outlets.add(contributions, owner, outlet, version, bind)
        return function(): ()
          remove()
          placements.ended(contributions, env, record)
        end
      end)
    end,
    setDefaultAppearance = function(_self: uiHost.Service, on: boolean): ()
      assert(type(on) == 'boolean', 'ui: default appearance is on or off')
      setDefaultAppearance(on)
    end,
    defaultAppearance = function(_self: uiHost.Service): boolean
      return kinds.defaultAppearance
    end,
    theme = function(_self: uiHost.Service): uiHost.Theme
      return current
    end,
    setAccessibility = function(_self: uiHost.Service, options: uiHost.AccessibilityOptions): ()
      assert(type(options) == 'table', 'ui: accessibility options are a table')
      local scale = options.textScale
      assert(
        scale == nil or (type(scale) == 'number' and scale >= 0.5 and scale <= 2),
        'ui: a text scale is from 0.5 to 2'
      )
      access = table.freeze(table.clone(options))
      themeService:setOptions { textScale = options.textScale, highContrast = options.highContrast }
    end,
    navigate = function(_self: uiHost.Service, direction: string): boolean
      local codes = keys.CODES
      if direction == 'next' or direction == 'previous' then
        return traversal.key(traverse, codes.tab, 'controller', if direction == 'previous' then { 'shift' } else {})
      end
      local code = (codes :: any)[direction]
      assert(type(code) == 'number', `ui: '{tostring(direction)}' is not a direction`)
      return traversal.key(traverse, code, 'controller')
    end,
    activate = function(_self: uiHost.Service): boolean
      return traversal.key(traverse, keys.CODES.enter, 'controller')
    end,
    dismiss = function(_self: uiHost.Service): boolean
      return traversal.key(traverse, keys.CODES.escape, 'controller')
    end,
    nextPanel = function(_self: uiHost.Service): boolean
      return traversal.nextPanel(traverse)
    end,
    find = function(_self: uiHost.Service, id: string): uiHost.Node?
      for _, entry in live do
        local name = entry.record.name
        if string.sub(id, 1, #name + 1) == name .. ':' then
          return panels.find(entry.record, string.sub(id, #name + 2))
        end
      end
      return nil
    end,
    inspectNodes = function(_self: uiHost.Service): inspection.Snapshot
      local result: { inspection.Registration } = {}
      -- Every node with a role is reported with its semantics, state, and box, so tests and assistive plugins can
      -- find it by id or by role and name.
      for _, node in semantics.nodes(livePanels()) do
        local described = semantics.of(env, node)
        local details: { [string]: string | number | boolean } = {
          kind = node.kind.name,
          role = semantics.role(node) or 'group',
          x = node.x,
          y = node.y,
          width = node.width,
          height = node.height,
          focused = node.host.focused,
          hovered = node.host.hovers > 0,
          enabled = not described.disabled and node.props.disabledReason == nil,
        }
        if described.name then
          details.label = described.name
        end
        if described.value ~= nil then
          details.value = described.value
        end
        for _, flag in { 'checked', 'selected', 'expanded' } do
          local value = (described :: any)[flag]
          if value ~= nil then
            details[flag] = value
          end
        end
        if type(node.props.disabledReason) == 'string' then
          details.disabledReason = node.props.disabledReason
        end
        table.insert(
          result,
          inspection.registration(
            'control',
            'ui-host.node',
            placements.ownerOf(node),
            semantics.id(node),
            not node.dead,
            details
          )
        )
      end
      return inspection.snapshot(result, nil, { 'kind semantics run under a protected call; visuals do not run' })
    end,
    findByRole = function(_self: uiHost.Service, role: uiHost.Role, name: string): uiHost.Node?
      for _, node in semantics.nodes(livePanels()) do
        if semantics.role(node) == role and semantics.of(env, node).name == name then
          return node.handle
        end
      end
      return nil
    end,
    inspect = function(_self: uiHost.Service): inspection.Snapshot
      local result: { inspection.Registration } = {}
      for _, entry in live do
        local record = entry.record
        local count = 0
        for _ in record.nodes do
          count += 1
        end
        table.insert(
          result,
          inspection.registration('panel', 'ui-host.newPanel', record.owner, record.name, not record.dead, {
            width = record.width,
            height = record.height,
            nodes = count,
            visible = motion.drawn(record),
            -- Whether the panel takes input, which it does not while hidden or faded out.
            pressable = motion.shown(record),
            presentation = record.presentation,
            curve = record.curve,
            curveAxis = record.curveAxis,
            inputLocked = record.locked,
            transformLocked = record.transformLocked,
            grabbable = record.grabbable,
          })
        )
      end
      -- Overrides are listed with their owners, so the manager shows which plugin changed which kind or visual.
      for _, override in registry.overridden(kinds) do
        table.insert(
          result,
          inspection.registration('override', 'ui-host.override', override.owner, override.name, true, {
            replaces = override.kind,
            active = not kinds.defaultAppearance,
          })
        )
      end
      -- Contributions are listed with their owners and the number of placements each renders in.
      for _, entry in outlets.inspect(contributions) do
        local contribution = entry.contribution
        table.insert(
          result,
          inspection.registration('contribution', 'ui-host.contribute', contribution.owner, contribution.outlet, true, {
            contributor = contribution.contributor,
            version = `{contribution.version.major}.{contribution.version.minor}`,
            placements = entry.placements,
          })
        )
      end
      return inspection.snapshot(
        result,
        { mode = current.mode, defaultAppearance = kinds.defaultAppearance },
        { 'kind and visual callbacks are not run' }
      )
    end,
  }
  return service
end

return plugin.provider<<Config, Settings, uiHost.Service>> {
  name = 'ui-host',
  schema = config.schema,
  capability = uiHost.capability,
  requires = {
    frame.capability,
    surfaces.capability,
    focusContract.capability,
    interaction.capability,
    themeContract.capability,
  },
  build = build,
}
