-- Draws a frame around each panel that a manipulation session can scale, and offers its handles for pointing: the
-- frame's edges and corners resize the panel's content, and the scale handle beyond its bottom-right corner scales the
-- panel uniformly. A press of the primary control on a handle starts a session that the drag drives and the release
-- commits, so snapping, cancellation, and undo apply. A drag is a press of a visible control, so the plugin registers
-- no bindings. See README.md.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local frameContract = require '@lunette-contracts/frame'
local surfaces = require '@lunette-contracts/surfaces'
local theme = require '@lunette-contracts/theme'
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

-- The frame of one panel: the panel, the surface that offers its handles for pointing, the frame's shape this frame,
-- and the region that each pointer hovers.
type Frame = {
  panel: Surface,
  surface: Surface,
  shape: geometry.Shape,
  hovered: { [Pointer]: geometry.Region },
}

-- A drag of one handle. The pointer is measured against the panel's shape and pose at the start, which a resize does
-- not move, so the panel's growth does not feed back into the drag. The content size and the content units per metre
-- at the start turn the pointer's travel into a content size.
type Drag = {
  frame: Frame,
  region: geometry.Region,
  shape: geometry.Shape,
  pose: Mat4,
  from: vector,
  content: interaction.ContentSize?,
  density: number?,
}

-- How many pieces each curved edge is drawn in.
local CURVE_SEGMENTS = 16
-- The least content size a drag proposes; the target's limits raise it to the least the content accepts.
local LEAST_CONTENT = 1e-3

-- A panel that the frame surrounds: a live, shown, posed surface of its own that a session can scale and that the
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

-- How far the surfaces attached to the panel, such as its titlebar, hang below its bottom edge, in metres.
local function hanging(panel: Surface, all: { Surface }): number
  local pose = panel.pose :: Mat4
  local inverse = lovr.math.mat4(pose):invert()
  local edge = -(panel.height :: number) / 2
  local below = 0
  for _, other in all do
    local redirect, placed, height = other.grabTarget, other.pose, other.height
    if other ~= panel and not other.dead and redirect and placed and height and redirect(other) == panel then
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
  local follower = workspaceFrame.follow(context, 'desktop/handles/workspace-frame')

  -- Each panel's frame, kept while the panel is framed so a pointer's hover stays on the same surface.
  local byPanel: { [Surface]: Frame } = {}
  local bySurface: { [Surface]: Frame } = {}
  local listed: { Surface } = {}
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

  -- The frame's thickness at the panel: the configured angle at the head's distance, or at one metre.
  local function band(panel: Surface, eyes: vector?): number
    local x, y, z = (panel.pose :: Mat4):getPosition()
    local distance = if eyes then vector.magnitude(vector.create(x, y, z) - eyes) else 1
    return math.tan(math.rad(settings.thickness)) * math.max(distance, 0.1)
  end

  local function newFrame(panel: Surface, shape: geometry.Shape): Frame
    local record: Frame
    local surface: Surface = {
      kind = nil,
      dead = false,
      grabbable = false,
      -- A hit lands in panel coordinates, from which the press and the hover find the region.
      raycast = function(
        self: Surface,
        origin: vector,
        direction: vector,
        _backFace: boolean?
      ): (number?, number?, number?)
        local pose = record.panel.pose
        if self.dead or pose == nil then
          return nil, nil, nil
        end
        local localOrigin, localDirection = toPanel(follower, pose, origin, direction)
        local u, v, distance = geometry.hit(record.shape, localOrigin, localDirection)
        if u and v and distance and geometry.region(record.shape, u, v) then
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
    record = { panel = panel, surface = surface, shape = shape, hovered = setmetatable({}, { __mode = 'k' }) :: any }
    return record
  end

  local function retire(record: Frame): ()
    byPanel[record.panel] = nil
    bySurface[record.surface] = nil
    local fields = record.surface :: any
    fields.dead = true
  end

  -- Frames each framed panel for this frame, and retires the frames of panels that left.
  local function refresh(): ()
    reading = true
    local ok, all = pcall(offered.all, offered)
    reading = false
    if not ok then
      error(all, 0)
    end
    local eyes = head()
    local seen: { [Surface]: boolean } = {}
    table.clear(listed)
    for _, panel in all do
      if not bySurface[panel] and framed(panel) then
        local target = service:targetFor(panel)
        if target then
          seen[panel] = true
          local shape: geometry.Shape = table.freeze {
            width = panel.width :: number,
            height = panel.height :: number,
            curve = panel.curve or 0,
            axis = panel.curveAxis or 0,
            below = hanging(panel, all),
            band = band(panel, eyes),
            resizable = target.supports.contentSize == true,
          }
          local record = byPanel[panel]
          if record then
            record.shape = shape
          else
            record = newFrame(panel, shape)
            byPanel[panel] = record
            bySurface[record.surface] = record
          end
          listed[#listed + 1] = record.surface
        end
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
  local function sample(shape: geometry.Shape, pose: Mat4, input: interaction.Input): vector?
    local origin, direction = toPanel(follower, pose, input.origin, input.direction)
    local u, v = geometry.hit(shape, origin, direction)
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
    local point = sample(drag.shape, drag.pose, input)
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
      if record == nil or pointer.session or not edge.primary or x == nil or y == nil then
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
      local from = sample(record.shape, held, input)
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
      regions[region] = true
    end
    for session, drag in drags do
      if drag.frame == record and session.live then
        regions[drag.region] = true
      end
    end
    return regions
  end

  local function drawFrame(pass: Pass, record: Frame, quiet: theme.Color, lit: theme.Color): ()
    local shape, pose = record.shape, record.panel.pose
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
    for _, line in geometry.outline(shape, CURVE_SEGMENTS) do
      for index = 1, #line - 1 do
        pass:capsule(geometry.place(shape, line[index]), geometry.place(shape, line[index + 1]), radius)
      end
    end
    local u, v, handleRadius = geometry.scaleHandle(shape)
    color = if regions.scale then lit else quiet
    pass:setColor(color[1], color[2], color[3], color[4])
    local centre = geometry.place(shape, vector.create(u, v, 0))
    pass:sphere(centre.x, centre.y, centre.z, handleRadius / 2)
    pass:pop()
  end

  frames:onDraw(context, {
    phase = 'scene',
    run = function(pass: Pass): ()
      if next(byPanel) == nil then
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
          if not record.panel.dead and record.panel.hidden ~= true then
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
