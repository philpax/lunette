-- Draws a frame around a panel that a manipulation session can scale while the user attends to it, and offers its
-- handles for pointing: the frame's edges and corners resize the panel's content, and the scale handle beyond its
-- bottom-right corner scales the panel uniformly. A press of the primary control on a handle starts a session that the
-- drag drives and the release commits, so snapping, cancellation, and undo apply. A drag is a press of a visible
-- control, so the plugin registers no bindings. See README.md.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local frameContract = require '@lunette-contracts/frame'
local surfaces = require '@lunette-contracts/surfaces'
local theme = require '@lunette-contracts/theme'
local focusContract = require '@lunette-contracts/focus'
local selectionContract = require '@lunette-contracts/selection'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local passState = require '@lunette-plugins/graphics/pass-state'
local config = require '@self/config'
local geometry = require '@self/private/geometry'

type Pointer = interaction.Pointer
type Session = interaction.Session
type Control = interaction.SessionControl
type Surface = interaction.Surface
type Target = interaction.Target

export type Config = config.Config
export type Settings = config.Settings

-- The surface that offers a frame's handles for pointing. Its fields are its own, so retiring it marks it dead.
type FrameSurface = {
  kind: nil,
  dead: boolean,
  grabbable: boolean,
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
  visible: boolean,
}

-- A drag of one handle. The pointer is measured against the panel's shape and pose at the start, which a resize does
-- not move, so the panel's growth does not feed back into the drag. The content size and the content units per metre
-- at the start turn the pointer's travel into a content size.
type Drag = {
  frame: Frame,
  region: geometry.Region,
  shape: geometry.Shape,
  built: geometry.Built,
  pose: Mat4,
  from: vector,
  content: interaction.ContentSize?,
  density: number?,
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

-- A panel that the frame can surround: a live, shown, posed surface of its own that a session can scale and that the
-- transform lock does not hold. A surface that directs its grab to another, such as a titlebar, belongs to that
-- surface's frame.
local function framed(surface: Surface): boolean
  local width, height = surface.width, surface.height
  return not surface.dead
    and surface.hidden ~= true
    and surface.transformLocked ~= true
    and surface.grabbable ~= false
    and surface.setPose ~= nil
    and surface.setSize ~= nil
    and surface.grabTarget == nil
    and surface.pose ~= nil
    and width ~= nil
    and height ~= nil
    and width > 0
    and height > 0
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

-- A ray in runtime space, in the panel's own frame: its origin and its direction from the panel's centre.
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
  local follower = workspaceFrame.follow(context, 'desktop/handles/workspace-frame')

  -- Each panel's frame, kept while the panel is framed so a pointer's hover stays on the same surface.
  local byPanel: { [Surface]: Frame } = {}
  local bySurface: { [Surface]: Frame } = {}
  local listed: { Surface } = {}
  -- The other surfaces offered at the last refresh, whose content a frame gives way to.
  local others: { Surface } = {}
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
        local localOrigin, localDirection = toPanel(follower, pose, origin, direction)
        local u, v, distance = geometry.hit(record.shape, record.built, localOrigin, localDirection)
        if u and v and distance and geometry.region(record.shape, u, v) then
          if covered(record, origin, direction, distance) then
            return nil, nil, nil
          end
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

  -- Whether the panel's window or monitor holds keyboard focus.
  local function focused(panel: Surface): boolean
    local connection = focus()
    local sink = if connection then connection.service:focusedSink() else nil
    local own = panel.sink
    return sink ~= nil and own ~= nil and own(panel) == sink
  end

  local function selected(target: Target): boolean
    local connection = selection()
    return connection ~= nil and connection.service:selected(target)
  end

  -- Whether the user attends to the panel: a pointer hovers it, a surface attached to it, or its frame, its content
  -- holds keyboard focus, it is selected, or a session moves or shapes it. Only then does its frame show and take
  -- input.
  local function attended(record: Frame, target: Target, attached: { Surface }?): boolean
    for pointer in table.clone(record.hovered) do
      if pointer.dead or pointer.hovered ~= record.surface then
        record.hovered[pointer] = nil
      end
    end
    if next(record.hovered) ~= nil or service:hovered(record.panel) then
      return true
    end
    for _, other in attached or {} do
      if service:hovered(other) then
        return true
      end
    end
    return service:sessionOf(target) ~= nil or focused(record.panel) or selected(target)
  end

  -- Frames each framed panel for this frame, keeps the geometry of each frame whose shape is unchanged, decides which
  -- frames the user attends to, and retires the frames of panels that left.
  local function refresh(): ()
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
    for _, panel in all do
      if bySurface[panel] then
        continue
      end
      others[#others + 1] = panel
      if not framed(panel) then
        continue
      end
      local target = service:targetFor(panel)
      if target == nil then
        continue
      end
      seen[panel] = true
      local record = byPanel[panel]
      local shape: geometry.Shape = table.freeze {
        width = panel.width :: number,
        height = panel.height :: number,
        curve = panel.curve or 0,
        axis = panel.curveAxis or 0,
        below = hanging(panel, attached[panel]),
        band = band(panel, eyes, if record then record.shape.band else nil),
        resizable = target.supports.contentSize == true,
      }
      if record == nil then
        record = newFrame(panel, shape)
        byPanel[panel] = record
        bySurface[record.surface] = record
      elseif not geometry.same(record.shape, shape) then
        record.shape, record.built = shape, geometry.build(shape, CURVE_SEGMENTS)
      end
      record.visible = attended(record, target, attached[panel])
      if record.visible then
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
    local point = sample(drag.shape, drag.built, drag.pose, input)
    if point == nil then
      return
    end
    if drag.region == 'scale' then
      local width = geometry.scale(drag.shape, drag.from, point)
      if width then
        control:propose { scale = math.max(width, pointer.tuning.resizeMinimum) }
      end
      return
    end
    local content, density = drag.content, drag.density
    if content and density then
      local width, height = geometry.resize(drag.region, drag.from, point, content, density)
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
      local content, scale, pose = start.contentSize, start.scale, record.panel.pose
      if region ~= 'scale' and (not target.supports.contentSize or content == nil or scale == nil) then
        return
      end
      if pose == nil then
        return
      end
      local held = lovr.math.newMat4(pose)
      local from = sample(record.shape, record.built, held, input)
      if from == nil then
        return
      end
      edge.consume()
      local control = service:begin(context, {
        target = target,
        interactor = pointer,
        -- Assists snap the edges that the drag moves.
        edges = geometry.edges(region),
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
        pose = held,
        from = from,
        content = content,
        density = if content and scale then content.width / scale else nil,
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

  local function drawFrame(pass: Pass, record: Frame, quiet: theme.Color, lit: theme.Color): ()
    local shape, built, pose = record.shape, record.built, record.panel.pose
    if pose == nil then
      return
    end
    local regions = active(record)
    local resizing = false
    for region in regions do
      resizing = resizing or region ~= 'scale'
    end
    pass:push()
    pass:transform(pose)
    local radius = shape.band / 4
    local color = if resizing then lit else quiet
    pass:setColor(color[1], color[2], color[3], color[4])
    for _, line in built.lines do
      for index = 1, #line - 1 do
        pass:capsule(line[index], line[index + 1], radius)
      end
    end
    local _, _, handleRadius = geometry.scaleHandle(shape)
    color = if regions.scale then lit else quiet
    pass:setColor(color[1], color[2], color[3], color[4])
    local centre = built.handle
    pass:sphere(centre.x, centre.y, centre.z, handleRadius)
    pass:pop()
  end

  frames:onDraw(context, {
    phase = 'scene',
    run = function(pass: Pass): ()
      if #listed == 0 then
        return
      end
      local colors = themes:current().colors
      local quiet = settings.color or colors.muted
      local lit = settings.activeColor or colors.accent
      passState.withRestore(pass, function(): ()
        pass:setShader()
        pass:setMaterial(nil)
        pass:transform(follower:current())
        for _, record in byPanel do
          if record.visible and not record.panel.dead and record.panel.hidden ~= true then
            drawFrame(pass, record, quiet, lit)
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
