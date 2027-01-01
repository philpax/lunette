-- A panel: a native layout tree, a root mount point, a surface for pointing, and the commit that brings the three
-- together each frame.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local uiHost = require '@lunette-contracts/ui-host'
local vocabulary = require '@lunette-contracts/vocabulary'
local records = require './records'
local tree = require './tree'
local layout = require './layout'
local input = require './input'
local shape = require './shape'
local placements = require './placements'
local motion = require './motion'
local panelProperties = require '@lunette-contracts/panel-properties'
local curved = require '@lunette-plugins/graphics/curved-surface'

local panel = {}

export type Provider = {
  read env: records.Environment,
  read router: input.Router,
  read offer: (records.Panel, vocabulary.Surface) -> (),
  read release: (records.Panel, uiHost.RemovalReason) -> (),
  read opened: (uiHost.Panel) -> (),
  read visibilityChanged: (records.Panel) -> (),
  -- A committed property change on a top-level panel, and the content cancellation an engaging input lock runs.
  read changed: (records.Panel) -> (),
  read cancelContent: (records.Panel) -> (),
  -- The record behind a panel handle this host made.
  read resolve: (uiHost.Panel) -> records.Panel,
  -- The surface a live panel offers.
  read surfaceOf: (records.Panel) -> vocabulary.Surface?,
  -- Gives the panel keyboard focus because the mouse moved onto its content, and answers whether it has focus then.
  read follow: (records.Panel) -> boolean,
  -- Gives the panel keyboard focus at its owner's request.
  read takeKeys: (records.Panel) -> boolean,
  -- Ends the keyboard focus of a panel that no longer shows, so the keys do not go to what nobody can see.
  read withdraw: (records.Panel) -> (),
}

local function positive(value: number?, label: string): ()
  if value ~= nil then
    assert(type(value) == 'number' and value > 0 and value < math.huge, `ui: the panel {label} is a positive length`)
  end
end

-- A finite curve in metres⁻¹ and a finite axis angle in radians, stored canonically. The shape limits how far a
-- curve wraps.
local function bend(curve: number, axis: number): (number, number)
  assert(type(curve) == 'number' and curve == curve and math.abs(curve) < math.huge, 'ui: a curve is a finite number')
  assert(type(axis) == 'number' and axis == axis and math.abs(axis) < math.huge, 'ui: a curve axis is a finite angle')
  return curve, curved.normalizeAxis(axis)
end

-- The layout sizes that a resize can request: down to a size that still holds a line of text, and without an upper
-- bound, because the layout scrolls or wraps what it cannot show.
local CONTENT_LIMITS: vocabulary.ContentLimits = table.freeze {
  minWidth = 0.05,
  minHeight = 0.03,
  maxWidth = math.huge,
  maxHeight = math.huge,
  whole = false,
}

-- A scale changes the curve that a surface reports, which rounds. A curve within this share of the reported one is that
-- curve, such as one that a session restores or commits, so the panel keeps the exact curve it was given.
local CURVE_ROUNDING = 1e-12

-- Builds the panel record, its handle, and its surface.
function panel.new(
  provider: Provider,
  owner: plugin.Owner,
  options: uiHost.PanelOptions,
  persistenceKey: string?
): (records.Panel, uiHost.Panel, vocabulary.Surface)
  assert(type(options) == 'table', 'ui: panel options are a table')
  assert(type(options.name) == 'string' and options.name ~= '', 'ui: a panel has a name')
  positive(options.width, 'width')
  positive(options.height, 'height')
  local opens = options.opens
  if opens ~= nil then
    assert(type(opens) == 'table' and options.pose == nil, 'ui: a panel opens at a pose or relative to the head')
    positive(opens.distance, 'opening distance')
    local drop, side = opens.drop, opens.side or 0
    assert(
      type(drop) == 'number' and drop == drop and math.abs(drop) < math.huge,
      'ui: an opening drop is a finite length'
    )
    assert(
      type(side) == 'number' and side == side and math.abs(side) < math.huge,
      'ui: an opening side is a finite length'
    )
  end
  local sizing = options.size or (if options.width and options.height then 'fixed' else 'content')
  assert(sizing == 'fixed' or sizing == 'content', `ui: '{tostring(sizing)}' is not a panel size`)
  if sizing == 'fixed' then
    assert(options.width and options.height, 'ui: a fixed panel has a width and a height')
  end
  local record = panel.record(provider, options.name, owner, sizing, options.width, options.height, options.pose)
  record.options = options
  record.locked = options.locked == true
  record.transformLocked = options.transformLocked == true
  local presentation = options.presentation or 'world'
  assert(
    presentation == 'world' or presentation == 'follow' or presentation == 'dialog' or presentation == 'attach',
    `ui: '{tostring(presentation)}' is not a presentation`
  )
  record.presentation = presentation
  record.visible = options.visible ~= false
  record.curve, record.curveAxis = bend(options.curve or 0, options.curveAxis or 0)
  record.grabbable = (presentation == 'world' or presentation == 'attach') and options.grabbable ~= false
  record.placeAhead = presentation == 'world' and options.pose == nil
  record.remembered = presentation == 'world' and record.grabbable
  record.placementKey = if record.remembered then record.name else nil
  if presentation == 'attach' then
    local target = options.target
    assert(target ~= nil and target.width and target.height, 'ui: an attached panel names a target surface')
    assert(options.height, 'ui: an attached panel has a height')
    record.target = target
    record.gap = options.gap or 0
    record.sizing = 'fixed'
    record.minWidth = target.width or 0
    record.width = target.width or 0
  end
  -- Panels that the host shows and hides fade in.
  if presentation == 'dialog' or presentation == 'follow' then
    record.fade = { value = 0, target = 1, velocity = 0 }
  end
  if presentation == 'dialog' then
    local modality = options.modality or 'panel'
    assert(modality == 'panel' or modality == 'session', `ui: '{tostring(modality)}' is not a modality`)
    record.modality = modality
    record.parent = if options.parent then provider.resolve(options.parent) else nil
  end
  local parent = record.parent
  record.essential = options.essential == true or (parent ~= nil and parent.essential)
  record.inputMethod = options.inputMethod == true
  record.passive = record.inputMethod or options.passive == true
  local env = provider.env

  local mount: uiHost.Mount = {
    bind = function(_self: uiHost.Mount, adapter: uiHost.Adapter): ()
      assert(
        type(adapter) == 'table' and type(adapter.render) == 'function',
        'ui: a mount adapter has a render function'
      )
      record.mount.adapter = adapter
      record.mount.scheduled = true
    end,
    schedule = function(_self: uiHost.Mount): ()
      record.mount.scheduled = true
    end,
    submit = function(_self: uiHost.Mount, element: uiHost.Element?): ()
      assert(record.mount.rendering, 'ui: a mount point accepts elements only while the host renders it')
      tree.submit(record, env, element)
    end,
    committed = function(_self: uiHost.Mount): boolean
      return record.mount.committed
    end,
  }

  local handle: uiHost.Panel
  local surface = panel.surface(provider, record, function(pose: Mat4): ()
    handle:setPose(pose)
  end)
  handle = {
    kind = 'toolkit',
    name = record.name,
    persistenceKey = persistenceKey,
    workspaceExcluded = options.workspaceExcluded == true or record.target ~= nil or record.parent ~= nil,
    dead = false,
    hidden = false,
    root = mount,
    pose = function(_self: uiHost.Panel): Mat4
      return lovr.math.mat4(record.pose)
    end,
    setPose = function(_self: uiHost.Panel, pose: Mat4): ()
      if not record.dead then
        record.pose:set(pose)
        record.placeAhead = nil
        record.revision += 1
      end
    end,
    size = function(_self: uiHost.Panel): (number, number)
      return record.width, record.height
    end,
    takeKeys = function(_self: uiHost.Panel): boolean
      return provider.takeKeys(record)
    end,
    setSize = function(_self: uiHost.Panel, width: number?, height: number?): ()
      positive(width, 'width')
      positive(height, 'height')
      if record.sizing == 'fixed' then
        record.width, record.height = width or record.width, height or record.height
      else
        record.maxWidth, record.maxHeight = width, height
        -- The host root's maximum is part of its style, so it is restyled at the next commit.
        record.rootSize = nil
        local change: lunette.LayoutChange = { op = 'style', id = layout.ROOT, style = layout.rootStyle(record) }
        table.insert(record.changes, change)
      end
    end,
    curve = function(_self: uiHost.Panel): number
      return record.curve
    end,
    curveAxis = function(_self: uiHost.Panel): number
      return record.curveAxis
    end,
    setCurve = function(_self: uiHost.Panel, curve: number, axis: number?, commit: boolean?): ()
      record.setCurve(record, curve, axis, if commit == nil then true else commit)
    end,
    locked = function(_self: uiHost.Panel): boolean
      return record.locked
    end,
    setLocked = function(_self: uiHost.Panel, locked: boolean, commit: boolean?): ()
      record.setLocked(record, locked, if commit == nil then true else commit)
    end,
    transformLocked = function(_self: uiHost.Panel): boolean
      return record.transformLocked
    end,
    setTransformLocked = function(_self: uiHost.Panel, locked: boolean, commit: boolean?): ()
      record.setTransformLocked(record, locked, if commit == nil then true else commit)
    end,
    grabbable = function(_self: uiHost.Panel): boolean
      return record.grabbable
    end,
    surface = function(_self: uiHost.Panel): vocabulary.Surface?
      return if record.dead then nil else record.surface
    end,
    properties = function(_self: uiHost.Panel): panelProperties.PanelProperties
      return panelProperties.propertiesOf {
        curve = record.curve,
        curveAxis = record.curveAxis,
        inputLocked = record.locked,
        transformLocked = record.transformLocked,
      }
    end,
    setGrabbable = function(_self: uiHost.Panel, grabbable: boolean): ()
      record.grabbable = (record.presentation == 'world' or record.presentation == 'attach') and grabbable == true
      record.sync()
    end,
    setPlacementKey = function(_self: uiHost.Panel, key: string?): ()
      assert(key == nil or (type(key) == 'string' and key ~= ''), 'ui: a placement key is a non-empty string')
      record.placementKey = key
      record.sync()
    end,
    setGap = function(_self: uiHost.Panel, gap: number): ()
      assert(type(gap) == 'number' and gap >= 0 and gap < math.huge, 'ui: a gap is a non-negative length')
      record.gap = gap
    end,
    setScale = function(_self: uiHost.Panel, scale: number): ()
      assert(record.presentation == 'attach', 'ui: only an attached panel takes a scale from its owner')
      assert(vocabulary.positiveSize(scale), 'ui: a scale is a positive finite factor')
      if scale ~= record.scale and not record.dead then
        record.scale = scale
        record.sync()
      end
    end,
    setOpacity = function(_self: uiHost.Panel, opacity: number): ()
      assert(type(opacity) == 'number' and opacity >= 0 and opacity <= 1, 'ui: an opacity is from 0 to 1')
      record.opacity.target = opacity
      provider.visibilityChanged(record)
    end,
    setVisible = function(_self: uiHost.Panel, visible: boolean): ()
      record.visible = visible == true
      provider.visibilityChanged(record)
    end,
    requestOpen = function(_self: uiHost.Panel): ()
      if not record.dead then
        provider.opened(handle)
      end
    end,
    destroy = function(_self: uiHost.Panel): ()
      panel.destroy(provider, record)
    end,
    find = function(_self: uiHost.Panel, path: string): uiHost.Node?
      return panel.find(record, path)
    end,
  }
  record.handle = handle
  local handleFields = handle :: any
  local syncSurface = record.sync
  record.sync = function(): ()
    handleFields.dead = record.dead
    syncSurface()
    handleFields.hidden = surface.hidden
  end
  record.sync()
  provider.offer(record, surface)
  return record, handle, surface
end

-- The surface through which the interaction service points at a panel. It keeps the record's sync function, which
-- publishes the size and liveness to the surface after each commit.
function panel.surface(provider: Provider, record: records.Panel, setPose: ((Mat4) -> ())?): vocabulary.Surface
  local env = provider.env
  local surface: vocabulary.Surface = {
    kind = nil,
    dead = false,
    grabbable = record.grabbable,
    placementKey = record.placementKey,
    above = record.above,
    -- The content root of a panel with a close control has the control's callback.
    requestClose = function(_self: vocabulary.Surface): boolean
      local root = record.root
      if record.dead or record.closing or not root or type(root.props.onClose) ~= 'function' then
        return false
      end
      root.handle:emit 'onClose'
      return true
    end,
    pose = record.pose,
    width = record.width,
    height = record.height,
    raycast = function(
      _self: vocabulary.Surface,
      origin: vector,
      direction: vector,
      backFace: boolean?
    ): (number?, number?, number?)
      if record.dead or record.closing or not motion.shown(record) or record.width <= 0 or record.height <= 0 then
        return nil, nil, nil
      end
      local frame = env.workspaceFrame()
      if not shape.reaches(record, frame, origin, direction) then
        return nil, nil, nil
      end
      local localOrigin, localDirection = shape.localRay(record, frame, origin, direction)
      -- A flat panel answers rays from behind only when asked, as window panels do.
      if record.curve == 0 and localDirection.z >= 0 and not backFace then
        return nil, nil, nil
      end
      local u, v, distance = shape.ray(record, localOrigin, localDirection, true)
      return u, v, if distance then distance * record.scale else nil
    end,
    project = function(_self: vocabulary.Surface, origin: vector, direction: vector): (number?, number?, number?)
      if record.width <= 0 or record.height <= 0 then
        return nil, nil, nil
      end
      local localOrigin, localDirection = shape.localRay(record, env.workspaceFrame(), origin, direction)
      local u, v, distance = shape.ray(record, localOrigin, localDirection, false)
      return u, v, if distance then distance * record.scale else nil
    end,
    -- A scale changes the panel's physical size: the width it asks for, in world metres, sets a uniform scale factor
    -- and keeps the layout. The panel's own curve is in layout metres, so the scale keeps its bend too.
    setSize = function(_self: vocabulary.Surface, width: number?, _height: number?): ()
      if record.dead or not width or not (width > 0) or width == math.huge or not (record.width > 0) then
        return
      end
      record.scale = width / record.width
      record.sync()
    end,
    -- A resize reflows the layout into a fixed layout size at the current scale, or at the scale that a width in metres
    -- gives the new size. The size is final at once, and so is the pose that an anchor gives it. An attached panel takes
    -- its size from its target, so it does not resize.
    setContentSize = if record.presentation == 'attach'
      then nil
      else function(
        self: vocabulary.Surface,
        width: number,
        height: number,
        metres: number?,
        anchor: vocabulary.Anchor?
      ): ()
        if
          record.dead
          or not vocabulary.positiveSize(width)
          or not vocabulary.positiveSize(height)
          or (metres ~= nil and not vocabulary.positiveSize(metres))
        then
          return
        end
        record.sizing = 'fixed'
        record.maxWidth, record.maxHeight = nil, nil
        record.width, record.height = width, height
        if metres then
          -- A change of density keeps the size in metres, and so the radius.
          local scale = metres / width
          record.curve *= scale / record.scale
          record.scale = scale
        end
        record.revision += 1
        record.sync()
        if anchor and setPose then
          setPose(curved.anchored(anchor, self.width :: number, self.height :: number, self.curve or 0))
        end
      end,
    contentLimits = if record.presentation == 'attach'
      then nil
      else function(_self: vocabulary.Surface): vocabulary.ContentLimits
        return CONTENT_LIMITS
      end,
    -- A session previews a bend, and its commit reaches the properties listeners, as the Settings popup's commit did.
    -- An attached panel takes its curve from its target, so it does not bend.
    setCurvature = if record.presentation == 'attach'
      then nil
      else function(self: vocabulary.Surface, curvature: vocabulary.Curvature, commit: boolean): ()
        if record.dead then
          return
        end
        local shown = self.curve or 0
        local kept = math.abs(curvature.curve - shown) <= CURVE_ROUNDING * math.abs(shown)
        record.setCurve(record, if kept then record.curve else curvature.curve * record.scale, curvature.axis, commit)
      end,
    resizing = false,
    triggerGrabs = function(_self: vocabulary.Surface, x: number, y: number): boolean
      return not record.dead and input.grabs(record, env, x, y)
    end,
    triggerDrags = function(_self: vocabulary.Surface, x: number, y: number): boolean
      return not record.dead and input.drags(record, env, x, y)
    end,
    frameAt = function(_self: vocabulary.Surface, x: number, y: number): boolean
      return not record.dead and (record.presentation == 'attach' or input.handled(record, x, y))
    end,
    followFocus = function(_self: vocabulary.Surface): boolean
      return provider.follow(record)
    end,
    onPointer = function(_self: vocabulary.Surface, event: vocabulary.PointerEvent): ()
      if not record.dead and (motion.shown(record) or event.kind == 'leave' or event.kind == 'cancel') then
        input.surface(provider.router, record, env, event)
      end
    end,
    setPose = if setPose
      then function(_self: vocabulary.Surface, pose: Mat4): ()
        setPose(pose)
      end
      else nil,
    -- Grabbing an attached panel grabs the surface it is attached to.
    grabTarget = if record.target
      then function(_self: vocabulary.Surface): vocabulary.Surface?
        local target = record.target
        return if target and not target.dead then target else nil
      end
      else nil,
  }
  local fields = surface :: any
  record.surface = surface
  record.sync = function(): ()
    fields.width, fields.height = record.width * record.scale, record.height * record.scale
    -- The content size is the layout size, which a resize sets and a scale keeps.
    local measured = record.width > 0 and record.height > 0
    fields.contentWidth = if measured then record.width else nil
    fields.contentHeight = if measured then record.height else nil
    -- The surface's curve is in the metres of its width, as every reader of the two expects.
    fields.curve, fields.curveAxis = record.curve / record.scale, record.curveAxis
    fields.grabbable = record.grabbable
    fields.selectable = record.presentation == 'world' and record.grabbable and not record.essential
    fields.placementKey = record.placementKey
    -- Input lock stays off the surface: the host routers refuse content only, so a header and its Settings control
    -- remain usable. A transform lock is a surface property the shared grab path reads.
    fields.transformLocked = record.transformLocked
    fields.dead = record.dead or record.closing or not motion.shown(record)
    fields.hidden = not record.dead and not record.closing and not motion.shown(record)
  end
  return surface
end

-- A panel record with no content. A content-sized panel takes the width and height as its maximum.
function panel.record(
  provider: Provider,
  name: string,
  owner: plugin.Owner,
  sizing: 'fixed' | 'content',
  width: number?,
  height: number?,
  pose: Mat4?
): records.Panel
  local record: records.Panel = {
    name = name,
    owner = owner,
    tree = nil :: any,
    root = nil,
    rootChild = nil,
    mount = { adapter = nil, scheduled = false, committed = false, rendering = false },
    nodes = {},
    moving = {},
    nextId = layout.ROOT + 1,
    changes = {},
    dirty = false,
    unplaced = true,
    raised = {},
    unpacked = true,
    redrawn = {},
    computed = false,
    sizing = sizing,
    maxWidth = if sizing == 'content' then width else nil,
    maxHeight = if sizing == 'content' then height else nil,
    width = width or 0,
    height = height or 0,
    pose = lovr.math.newMat4(pose or lovr.math.mat4()),
    visible = true,
    dead = false,
    grabbable = false,
    revision = 0,
    sync = function(): () end,
    options = nil,
    handle = nil,
    ownership = nil,
    locked = false,
    transformLocked = false,
    setCurve = function(): () end,
    setLocked = function(): () end,
    setTransformLocked = function(): () end,
    overlay = nil,
    focused = nil,
    session = nil,
    fade = nil,
    opacity = motion.channel(1),
    ghosts = {},
    closing = false,
    essential = false,
    suppressed = false,
    hiders = {},
    inputMethod = false,
    passive = false,
    presentation = 'world',
    curve = 0,
    curveAxis = 0,
    scale = 1,
    target = nil,
    gap = 0,
    rootSize = nil,
    parent = nil,
    modality = nil,
    followTarget = nil,
    placements = {},
    surface = nil,
  }
  -- A committed property change reaches the host's properties listeners; a preview applies without saving.
  record.setCurve = function(self: records.Panel, curve: number, axis: number?, commit: boolean?)
    local value, angle = bend(curve, axis or self.curveAxis)
    local changed = self.curve ~= value or self.curveAxis ~= angle
    if not changed and commit ~= true then
      return
    end
    self.curve, self.curveAxis = value, angle
    self.revision += 1
    self.sync()
    if commit == true then
      provider.changed(self)
    end
  end
  record.setLocked = function(self: records.Panel, locked: boolean, commit: boolean?)
    local value = locked == true
    local changed = self.locked ~= value
    if not changed and commit ~= true then
      return
    end
    -- Cancelling before the flag applies lets the content captures, focus, and touches end under the old routing.
    if value and not self.locked then
      provider.cancelContent(self)
    end
    self.locked = value
    self.sync()
    if commit == true then
      provider.changed(self)
    end
  end
  record.setTransformLocked = function(self: records.Panel, locked: boolean, commit: boolean?)
    local value = locked == true
    if self.transformLocked == value and commit ~= true then
      return
    end
    self.transformLocked = value
    self.sync()
    if commit == true then
      provider.changed(self)
    end
  end
  record.tree = layout.newTree(record)
  return record
end

-- Outlet contributions that place outlets of their own nest; a commit renders this many levels of them, and a deeper
-- level renders in the next commit.
local CONTRIBUTION_PASSES = 8

-- Renders the mount point when it has scheduled work, re-expands and restyles dirty nodes, and recomputes layout.
-- The contributions to the panel's outlets render after the root, so they see the props it placed them with.
function panel.commit(provider: Provider, record: records.Panel): ()
  if record.dead then
    return
  end
  local env = provider.env
  local mount = record.mount
  if mount.scheduled and mount.adapter then
    mount.scheduled = false
    mount.rendering = true
    local adapter = mount.adapter
    env.protect(`ui: panel '{record.name}' render`, function(): ()
      adapter.render()
    end)
    mount.rendering = false
  end
  for _ = 1, CONTRIBUTION_PASSES do
    if placements.pending(record) then
      placements.render(env, record)
    end
    if record.dirty then
      record.dirty = false
      tree.refresh(record, env)
    end
    if not placements.pending(record) then
      break
    end
  end
  placements.committed(record)
  layout.commit(record, env)
  -- Placement here, not only at draw, lets hit testing in the same frame see this commit's layout.
  layout.place(record)
  mount.committed = mount.adapter ~= nil
  record.sync()
end

function panel.destroy(provider: Provider, record: records.Panel, reason: uiHost.RemovalReason?): ()
  if record.dead then
    return
  end
  record.dead = true
  provider.visibilityChanged(record)
  local mount = record.mount
  if mount.adapter and mount.adapter.unmount then
    local unmount = mount.adapter.unmount
    provider.env.protect(`ui: panel '{record.name}' unmount`, function(): ()
      unmount()
    end)
  end
  mount.rendering = true
  tree.submit(record, provider.env, nil)
  mount.rendering = false
  mount.adapter = nil
  provider.release(record, reason or 'explicit')
end

-- Finds a node by its key path from the content root, such as 'controls/enabled'. Unkeyed nodes are addressed by
-- their slot.
function panel.find(record: records.Panel, path: string): uiHost.Node?
  local node = record.root
  if not node then
    return nil
  end
  -- A portal's children are its overlay's root, which is searched through like an unkeyed wrapper.
  local function childrenOf(parent: records.Node): { records.Node }
    local opened = parent.overlay
    if opened and opened.root then
      return { opened.root }
    end
    return parent.children
  end
  local function child(parent: records.Node, slot: string): records.Node?
    for _, candidate in childrenOf(parent) do
      if candidate.slot == slot or candidate.key == slot then
        return candidate
      end
    end
    -- Composite expansions and unkeyed wrappers are searched through, so a path names only keyed nodes.
    for _, candidate in childrenOf(parent) do
      if candidate.key == nil then
        local found = child(candidate, slot)
        if found then
          return found
        end
      end
    end
    return nil
  end
  for segment in string.gmatch(path, '[^/]+') do
    local found = child(node :: records.Node, segment)
    if not found then
      return nil
    end
    node = found
  end
  return node and node.handle
end

return panel
