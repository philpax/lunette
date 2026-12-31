-- Draws a frame around a panel that a manipulation session can scale while the user attends to it, marks the panel or the
-- frame that keys go to, and offers the frame's handles for pointing: the frame's edges and corners resize the panel's
-- content, and the dot beyond its bottom-right corner scales the panel uniformly, or with Shift changes its density. The
-- edges opposite the dragged ones stay in place. A press of the primary control on a handle starts a session that the drag
-- drives and the release commits, so snapping, cancellation, and undo apply. See README.md.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local frameContract = require '@lunette-contracts/frame'
local surfaces = require '@lunette-contracts/surfaces'
local theme = require '@lunette-contracts/theme'
local bindings = require '@lunette-contracts/bindings'
local registrations = require '@lunette-plugins/input/binding-registrations'
local focusContract = require '@lunette-contracts/focus'
local selectionContract = require '@lunette-contracts/selection'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local passState = require '@lunette-plugins/graphics/pass-state'
local curved = require '@lunette-plugins/graphics/curved-surface'
local density = require '@lunette-plugins/manipulation/density'
local config = require '@self/config'
local geometry = require '@self/private/geometry'

type Pointer = interaction.Pointer
type Session = interaction.Session
type Control = interaction.SessionControl
type Surface = interaction.Surface
type Target = interaction.Target

export type Config = config.Config
export type Settings = config.Settings

-- The surface that offers a frame's handles for pointing. It directs its grab to its panel, so a binding that acts on the
-- panel under the cursor acts on that panel over its frame. Its fields are its own, so retiring it marks it dead.
type FrameSurface = {
  kind: nil,
  dead: boolean,
  grabbable: boolean,
  grabTarget: (Surface) -> Surface?,
  frameAt: (Surface, number, number) -> boolean,
  framePartAt: (Surface, number, number) -> 'frame-edge' | 'handle',
  raycast: (Surface, vector, vector, boolean?) -> (number?, number?, number?),
  triggerDrags: (Surface, number, number) -> boolean,
  onPointer: (Surface, interaction.PointerEvent) -> (),
}

-- The frame of one panel: the panel, the surface that offers its handles, the frame's shape and the geometry built for
-- it, the region that each pointer hovers, and whether the frame shows and takes input this frame.
type Frame = {
  panel: Surface,
  surface: FrameSurface,
  shape: geometry.Shape,
  built: geometry.Built,
  hovered: { [Pointer]: geometry.Region? },
  -- Whether a pointer was between the panel and its handles at the last pointing update.
  approached: boolean,
  visible: boolean,
}

-- The outline of a panel that keys go to and that has no frame, such as a dialog or one under the transform lock.
type Outline = { read panel: Surface, read shape: geometry.Shape, read built: geometry.Built }

-- A drag of one handle. The pointer is measured against the panel's shape and pose at the start, so neither the panel's
-- growth nor its motion feeds back into the drag. A bent panel slides along the cylinder that it has at the start, so its
-- dragged edge stays on the surface that the pointer is measured on. The content size and the density at the start turn
-- the pointer's travel into a content size.
type Drag = {
  frame: Frame,
  region: geometry.Region,
  shape: geometry.Shape,
  built: geometry.Built,
  pose: Mat4,
  from: vector,
  -- The track of a drag of the scale handle.
  track: geometry.Track?,
  start: interaction.TargetState,
  -- Whether the scale handle changes the density rather than the width.
  dense: boolean,
}

local SPECS: { bindings.Spec } = {
  {
    name = 'scale',
    title = 'Scale',
    description = "Scales the panel by the dot at its frame's bottom-right corner.",
    context = 'always',
    subject = 'panel',
    keyboardMouse = {
      label = 'Drag the corner dot',
      inputs = {
        {
          kind = 'mouse',
          controls = { 'primary' },
          gestures = { 'drag' },
          surfaces = { 'handle' },
        },
      },
    },
  },
  {
    name = 'density',
    title = 'Fit more or less',
    description = "Changes how much content fits in the panel, which keeps its size, by the dot at its frame's "
      .. 'bottom-right corner.',
    context = 'always',
    subject = 'panel',
    keyboardMouse = {
      label = 'Shift+drag the dot',
      inputs = {
        {
          kind = 'mouse',
          controls = { 'primary' },
          modifiers = { 'shift' },
          gestures = { 'drag' },
          surfaces = { 'handle' },
        },
      },
    },
  },
}

-- How many pieces each curved edge is drawn in.
local CURVE_SEGMENTS = 16
-- The least content size a drag proposes; the target's limits raise it to the least the content accepts.
local LEAST_CONTENT = 1e-3
-- The fraction of its thickness that a frame's measured thickness may drift by before the frame takes it, so head
-- motion does not rebuild a frame's geometry every frame.
local BAND_DRIFT = 0.1
-- How far, in metres, another surface's content may lie behind a frame's hit and still take the hit, so a frame gives
-- way to a neighbour that snapping put edge to edge in its plane.
local COPLANAR = 1e-3

-- Whether a surface has a shape to outline.
local function outlined(surface: Surface): boolean
  local width, height = surface.width, surface.height
  return not surface.dead
    and surface.hidden ~= true
    and surface.pose ~= nil
    and width ~= nil
    and height ~= nil
    and width > 0
    and height > 0
end

-- A panel that the frame can surround: a live, shown, posed surface of its own that a session can scale and that the
-- transform lock does not hold. A surface that directs its grab to another, such as a titlebar, belongs to that
-- surface's frame.
local function framed(surface: Surface): boolean
  return outlined(surface)
    and surface.transformLocked ~= true
    and surface.grabbable ~= false
    and surface.setPose ~= nil
    and surface.setSize ~= nil
    and surface.grabTarget == nil
end

-- The surfaces attached to each panel, such as its titlebar, which direct their grab to it.
local function attachments(all: { Surface }): { [Surface]: { Surface } }
  local attached: { [Surface]: { Surface } } = {}
  for _, other in all do
    local redirect = other.grabTarget
    local owner = if redirect and not other.dead then redirect(other) else nil
    if owner then
      local list = attached[owner]
      if list == nil then
        list = {}
        attached[owner] = list
      end
      table.insert(list, other)
    end
  end
  return attached
end

-- How far the surfaces attached to the panel hang below its bottom edge, in metres.
local function hanging(panel: Surface, attached: { Surface }?): number
  if attached == nil then
    return 0
  end
  local inverse = lovr.math.mat4(panel.pose :: Mat4):invert()
  local edge = -(panel.height :: number) / 2
  local below = 0
  for _, other in attached do
    local placed, height = other.pose, other.height
    if placed and height then
      local _, y = lovr.math.mat4(inverse):mul(placed):getPosition()
      below = math.max(below, edge - (y - height / 2))
    end
  end
  return below
end

-- A ray in runtime space, in the panel's own frame: its origin from the panel's centre, and its direction.
local function toPanel(
  follower: workspaceFrame.Follower,
  pose: Mat4,
  origin: vector,
  direction: vector
): (vector, vector)
  local inverse = lovr.math.mat4(pose):invert()
  local start = follower:pointToFrame(origin)
  local ahead = start + follower:directionToFrame(direction)
  local x, y, z = inverse:mul(start.x, start.y, start.z)
  local ax, ay, az = inverse:mul(ahead.x, ahead.y, ahead.z)
  return vector.create(x, y, z), vector.create(ax - x, ay - y, az - z)
end

local function init(context: plugin.Context, settings: Settings): ()
  local service: interaction.Service = context:require(interaction.capability)
  local frames: frameContract.Service = context:require(frameContract.capability)
  local offered: surfaces.Service = context:require(surfaces.capability)
  local themes: theme.Service = context:require(theme.capability)
  local focus = plugin.connectOptional(context, 'desktop/handles/focus', focusContract.capability)
  local selection = plugin.connectOptional(context, 'desktop/handles/selection', selectionContract.capability)
  local bound = registrations.connect(context, 'desktop/handles/bindings', SPECS)
  local follower = workspaceFrame.follow(context, 'desktop/handles/workspace-frame')

  -- Each panel's frame, kept while the panel is framed so a pointer's hover stays on the same surface.
  local byPanel: { [Surface]: Frame } = {}
  local bySurface: { [Surface]: Frame } = {}
  local listed: { Surface } = {}
  -- The other surfaces offered at the last refresh, whose content a frame gives way to.
  local others: { Surface } = {}
  -- The panel whose frame takes the keys now, because the mouse cursor is on it.
  local taking: Surface? = nil
  -- The outlines of the panels without a frame that keys go to.
  local bare: { Outline } = {}
  -- What holds keyboard focus: a sink, or the surface of a toolkit panel.
  local focusedSink: lunette.Sink?, focusedSurface: Surface? = nil, nil
  -- The drags in progress, by the session's read-only view.
  local drags: { [Session]: Drag } = {}
  -- Set while this plugin reads the offered surfaces, which include its own offer.
  local reading = false

  local function head(): vector?
    local headset = lovr.headset
    if not headset or not headset.isTracked 'head' then
      return nil
    end
    local x, y, z = headset.getPose 'head'
    return follower:pointToFrame(vector.create(x, y, z))
  end

  -- The frame's thickness at the panel: the configured angle at the head's distance, or at one metre. A frame keeps
  -- its thickness while the measured one stays within the drift.
  local function band(panel: Surface, eyes: vector?, kept: number?): number
    local x, y, z = (panel.pose :: Mat4):getPosition()
    local distance = if eyes then vector.magnitude(vector.create(x, y, z) - eyes) else 1
    local measured = math.tan(math.rad(settings.thickness)) * math.max(distance, 0.1)
    if kept and math.abs(measured - kept) <= kept * BAND_DRIFT then
      return kept
    end
    return measured
  end

  -- Whether another surface's content lies at the hit, or nearer, along the ray.
  local function covered(record: Frame, origin: vector, direction: vector, distance: number): boolean
    for _, other in others do
      if other ~= record.panel and not other.dead and other.hidden ~= true then
        local _, _, reached = other:raycast(origin, direction)
        if reached and reached <= distance + COPLANAR then
          return true
        end
      end
    end
    return false
  end

  local function newFrame(panel: Surface, shape: geometry.Shape): Frame
    local record: Frame
    local surface: FrameSurface = {
      kind = nil,
      dead = false,
      grabbable = false,
      grabTarget = function(_self: Surface): Surface?
        return record.panel
      end,
      frameAt = function(_self: Surface, _x: number, _y: number): boolean
        return true
      end,
      framePartAt = function(_self: Surface, x: number, y: number): 'frame-edge' | 'handle'
        return if geometry.region(record.shape, x, y) == 'scale' then 'handle' else 'frame-edge'
      end,
      -- A hit lands in panel coordinates, from which the press and the hover find the region. A hidden frame takes no
      -- hit, and a hit on another surface's content in the frame's plane is that surface's.
      raycast = function(
        _self: Surface,
        origin: vector,
        direction: vector,
        _backFace: boolean?
      ): (number?, number?, number?)
        local pose = record.panel.pose
        if record.surface.dead or not record.visible or pose == nil then
          return nil, nil, nil
        end
        local centre = follower:pointToRuntime(vector.create(pose:getPosition()))
        if not curved.reaches(centre, record.built.radius * math.max(pose:getScale()), origin, direction) then
          return nil, nil, nil
        end
        local localOrigin, localDirection = toPanel(follower, pose, origin, direction)
        local u, v, distance = geometry.hit(record.shape, record.built, localOrigin, localDirection)
        if not u or not v or not distance then
          return nil, nil, nil
        end
        local region = geometry.region(record.shape, u, v)
        if not region and not geometry.nearby(record.shape, u, v) then
          return nil, nil, nil
        end
        if covered(record, origin, direction, distance) then
          return nil, nil, nil
        end
        -- The scale handle stands clear of the panel, so the frame stays while a pointer crosses the gap to it.
        record.approached = true
        if region then
          return u, v, distance
        end
        return nil, nil, nil
      end,
      -- A press on a handle drags it, so the laser keeps its ray live rather than holding it still for a click.
      triggerDrags = function(_self: Surface, _x: number, _y: number): boolean
        return true
      end,
      onPointer = function(_self: Surface, event: interaction.PointerEvent): ()
        local x, y = event.x, event.y
        if (event.kind == 'enter' or event.kind == 'move') and x and y then
          record.hovered[event.pointer] = geometry.region(record.shape, x, y)
        elseif event.kind == 'leave' then
          record.hovered[event.pointer] = nil
        end
      end,
    }
    record = {
      panel = panel,
      surface = surface,
      shape = shape,
      built = geometry.build(shape, CURVE_SEGMENTS),
      hovered = {},
      approached = false,
      visible = false,
    }
    return record
  end

  local function retire(record: Frame): ()
    byPanel[record.panel] = nil
    bySurface[record.surface] = nil
    record.surface.dead = true
    record.visible = false
  end

  -- Whether the panel's content holds keyboard focus.
  local function focused(panel: Surface): boolean
    if focusedSurface == panel then
      return true
    end
    local own = panel.sink
    return focusedSink ~= nil and own ~= nil and own(panel) == focusedSink
  end

  -- The panel whose frame has the mouse cursor on it while the keys are lunette's for that.
  local function takesKeys(): Surface?
    if bound:claimed 'keys' ~= 'lunette' then
      return nil
    end
    local under = service:under 'mouse'
    return if under and under.part == 'frame' then under.panel else nil
  end

  local function selected(target: Target): boolean
    local connection = selection()
    return connection ~= nil and connection.service:selected(target)
  end

  -- Whether the user attends to the panel: a pointer hovers it, a surface attached to it, or its frame, or is on its way
  -- from there to a handle, its content
  -- holds keyboard focus, its frame takes the keys, it is selected, or a session moves or shapes it. Only then does its
  -- frame show and take input.
  local function attended(record: Frame, target: Target, attached: { Surface }?): boolean
    for pointer in record.hovered do
      if pointer.dead or pointer.hovered ~= record.surface then
        record.hovered[pointer] = nil
      end
    end
    local approached = record.approached
    record.approached = false
    if approached or next(record.hovered) ~= nil or service:hovered(record.panel) then
      return true
    end
    if attached then
      for _, other in attached do
        if service:hovered(other) then
          return true
        end
      end
    end
    return taking == record.panel or service:sessionOf(target) ~= nil or focused(record.panel) or selected(target)
  end

  -- Decides which panels the user attends to, shapes the frames of those for this frame, keeps the geometry of each
  -- frame whose shape is unchanged, and retires the frames of panels that left. The frame of a panel that the user does
  -- not attend to neither draws nor takes input, so its shape waits.
  local function refresh(): ()
    -- Before this plugin's own offer is rebuilt, because the cursor can rest on a frame.
    taking = takesKeys()
    local connection = focus()
    focusedSink = if connection then connection.service:focusedSink() else nil
    focusedSurface = if connection then connection.service:focusedSurface() else nil
    reading = true
    local ok, all = pcall(offered.all, offered)
    reading = false
    if not ok then
      error(all, 0)
    end
    local eyes = head()
    local attached = attachments(all)
    local seen: { [Surface]: boolean } = {}
    table.clear(listed)
    table.clear(others)
    local outlines = bare
    bare = {}
    local function shapeOf(panel: Surface, kept: geometry.Shape?, resizable: boolean): geometry.Shape
      return table.freeze {
        width = panel.width :: number,
        height = panel.height :: number,
        curve = panel.curve or 0,
        axis = panel.curveAxis or 0,
        below = hanging(panel, attached[panel]),
        band = band(panel, eyes, if kept then kept.band else nil),
        resizable = resizable,
      }
    end
    for _, panel in all do
      if bySurface[panel] then
        continue
      end
      others[#others + 1] = panel
      local target = if framed(panel) then service:targetFor(panel) else nil
      if target == nil then
        if outlined(panel) and (panel == taking or focused(panel)) then
          local kept: Outline? = nil
          for _, outline in outlines do
            if outline.panel == panel then
              kept = outline
            end
          end
          local shape = shapeOf(panel, if kept then kept.shape else nil, false)
          table.insert(
            bare,
            if kept and geometry.same(kept.shape, shape)
              then kept
              else { panel = panel, shape = shape, built = geometry.build(shape, CURVE_SEGMENTS) }
          )
        end
        continue
      end
      seen[panel] = true
      local record = byPanel[panel]
      if record == nil then
        record = newFrame(panel, shapeOf(panel, nil, target.supports.contentSize == true))
        byPanel[panel] = record
        bySurface[record.surface] = record
      end
      record.visible = attended(record, target, attached[panel])
      if record.visible then
        local shape = shapeOf(panel, record.shape, target.supports.contentSize == true)
        if not geometry.same(record.shape, shape) then
          record.shape, record.built = shape, geometry.build(shape, CURVE_SEGMENTS)
        end
        listed[#listed + 1] = record.surface
      end
    end
    for panel, record in table.clone(byPanel) do
      if not seen[panel] then
        retire(record)
      end
    end
  end

  offered:offer(context, {
    name = 'desktop/handles',
    list = function(): { Surface }
      return if reading then {} else table.clone(listed)
    end,
  })

  -- The point where the input's ray meets the panel's shape at the start of the drag, in panel coordinates.
  local function sample(shape: geometry.Shape, built: geometry.Built, pose: Mat4, input: interaction.Input): vector?
    local origin, direction = toPanel(follower, pose, input.origin, input.direction)
    local u, v = geometry.hit(shape, built, origin, direction)
    return if u and v then vector.create(u, v, 0) else nil
  end

  local function onInput(
    control: Control,
    pointer: Pointer,
    input: interaction.Input,
    _: { read [number]: Surface }
  ): ()
    local drag = drags[control.session]
    if drag == nil then
      return
    end
    if input.buttons.left ~= true then
      control:commit()
      return
    end
    local track = drag.track
    if track then
      local origin, direction = toPanel(follower, drag.pose, input.origin, input.direction)
      local factor = geometry.scale(track, origin, vector.normalize(direction))
      if drag.dense then
        local limits = drag.frame.panel.contentLimits
        local held = if limits then limits(drag.frame.panel) else nil
        local proposal = density.scaled(drag.start, factor, held)
        if proposal then
          -- The width stays, so there is no edge to snap.
          control:propose(proposal, 'exact')
        end
      else
        control:propose { scale = math.max(drag.shape.width * factor, pointer.tuning.resizeMinimum) }
      end
      return
    end
    local point = sample(drag.shape, drag.built, drag.pose, input)
    if point == nil then
      return
    end
    local content, units = drag.start.contentSize, density.of(drag.start)
    if content and units then
      local width, height = geometry.resize(drag.region, drag.from, point, content, units)
      control:propose {
        contentSize = { width = math.max(width, LEAST_CONTENT), height = math.max(height, LEAST_CONTENT) },
      }
    end
  end

  service:onEdge(context, {
    run = function(pointer: Pointer, input: interaction.Input, edge: interaction.Edge): ()
      local record = bySurface[edge.surface]
      local x, y = edge.x, edge.y
      if record == nil or not record.visible or pointer.session or not edge.primary or x == nil or y == nil then
        return
      end
      local region = geometry.region(record.shape, x, y)
      local target = service:targetFor(record.panel)
      if region == nil or target == nil then
        return
      end
      local start = target:state()
      local pose = record.panel.pose
      local resizes = target.supports.contentSize and density.of(start) ~= nil
      if region ~= 'scale' and not resizes then
        return
      end
      local shift = frames:isKeyDown 'lshift' or frames:isKeyDown 'rshift'
      local dense = region == 'scale' and resizes and pointer.kind == 'mouse' and shift
      if pose == nil then
        return
      end
      local placed = lovr.math.newMat4(pose)
      local from = sample(record.shape, record.built, placed, input)
      if from == nil then
        return
      end
      local track: geometry.Track? = nil
      if region == 'scale' then
        track =
          geometry.track(record.shape, record.built, from, (toPanel(follower, placed, input.origin, input.direction)))
        if track == nil then
          return
        end
      end
      edge.consume()
      local control = service:begin(context, {
        target = target,
        interactor = pointer,
        -- The opposite edges stay in place, and assists snap the ones that the drag moves. A change of density moves none.
        edges = if dense then nil else geometry.edges(region),
        chosenBy = if dense then 'shift' else nil,
        onInput = onInput,
        onEnded = function(ended: Control, _ending: interaction.Ending): ()
          drags[ended.session] = nil
        end,
      })
      if control == nil then
        return
      end
      drags[control.session] = {
        frame = record,
        region = region,
        shape = record.shape,
        built = record.built,
        pose = placed,
        from = from,
        track = track,
        start = start,
        dense = dense,
      }
    end,
  })

  frames:onUpdate(context, {
    phase = 'scene',
    -- After the owners and placement memory have posed and sized their panels this frame.
    order = 100,
    run = function(_dt: number): ()
      refresh()
    end,
  })

  -- Gives a frame the shape that its panel has now. Pointers run after the update that shapes the frames, so a drag that
  -- scales a panel, or resizes a toolkit panel, would otherwise draw the frame of the size before at the new pose.
  local function fit(record: Frame): ()
    local kept, panel = record.shape, record.panel
    local width, height, curve, axis = panel.width, panel.height, panel.curve or 0, panel.curveAxis or 0
    if
      width == nil
      or height == nil
      or (width == kept.width and height == kept.height and curve == kept.curve and axis == kept.axis)
    then
      return
    end
    local shape: geometry.Shape = table.freeze {
      width = width,
      height = height,
      curve = curve,
      axis = axis,
      below = kept.below,
      band = kept.band,
      resizable = kept.resizable,
    }
    record.shape, record.built = shape, geometry.build(shape, CURVE_SEGMENTS)
  end

  -- The regions to highlight on a frame: those its pointers hover and the one each drag holds.
  local function active(record: Frame): { [geometry.Region]: boolean }
    local regions: { [geometry.Region]: boolean } = {}
    for _, region in record.hovered do
      if region then
        regions[region] = true
      end
    end
    for session, drag in drags do
      if drag.frame == record and session.live then
        regions[drag.region] = true
      end
    end
    return regions
  end

  local function drawLines(pass: Pass, shape: geometry.Shape, built: geometry.Built, color: theme.Color): ()
    pass:setColor(color[1], color[2], color[3], color[4])
    for _, line in built.lines do
      for index = 1, #line - 1 do
        pass:capsule(line[index], line[index + 1], shape.band * geometry.LINE)
      end
    end
  end

  -- `typed` colours the outline of the panel that keys go to.
  local function drawFrame(pass: Pass, record: Frame, quiet: theme.Color, typed: theme.Color, lit: theme.Color): ()
    local shape, built, pose = record.shape, record.built, record.panel.pose
    if pose == nil then
      return
    end
    local regions = active(record)
    -- The scale handle lights alone. Everywhere else on the frame, its titlebar included, the whole outline lights.
    local lights = taking == record.panel and not regions.scale
    for region in regions do
      lights = lights or region ~= 'scale'
    end
    pass:push()
    pass:transform(pose)
    local keyed = lights or (taking == nil and focused(record.panel))
    -- The lines are the handles of a resize. Without one, as around a mirror, they only show where the keys go.
    if shape.resizable or keyed then
      drawLines(pass, shape, built, if lights then lit elseif keyed then typed else quiet)
    end
    local _, _, handleRadius = geometry.scaleHandle(shape)
    local color = if regions.scale then lit else quiet
    pass:setColor(color[1], color[2], color[3], color[4])
    local centre = built.handle
    pass:sphere(centre.x, centre.y, centre.z, handleRadius)
    pass:pop()
  end

  frames:onDraw(context, {
    phase = 'scene',
    run = function(pass: Pass): ()
      if #listed == 0 and #bare == 0 then
        return
      end
      local colors = themes:current().colors
      local quiet = settings.color or colors.muted
      local lit = settings.activeColor or colors.accent
      local typed = settings.focusColor or colors.ink
      passState.withRestore(pass, function(): ()
        pass:setShader()
        pass:setMaterial(nil)
        pass:transform(follower:shared())
        for _, record in byPanel do
          if record.visible and not record.panel.dead and record.panel.hidden ~= true then
            fit(record)
            drawFrame(pass, record, quiet, typed, lit)
          end
        end
        for _, outline in bare do
          if outlined(outline.panel) then
            pass:push()
            pass:transform(outline.panel.pose :: Mat4)
            local color = if taking == outline.panel then lit elseif taking then quiet else typed
            drawLines(pass, outline.shape, outline.built, color)
            pass:pop()
          end
        end
      end)
    end,
  })

  context:effect(function(): () -> ()
    return function(): ()
      for _, record in table.clone(byPanel) do
        retire(record)
      end
    end
  end)
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/handles',
  requires = { interaction.capability, frameContract.capability, surfaces.capability, theme.capability },
  schema = config.schema,
  init = init,
}
