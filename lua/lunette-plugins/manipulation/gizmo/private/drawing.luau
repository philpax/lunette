-- Draws a gizmo's handles: each translation arrow, plane handle, and rotation ring in the colour of its axis, the scale
-- handle in the theme's ink, and the done handle in the theme's success colour with a check mark. A handle that a
-- pointer hovers or that a drag holds is drawn lighter, and a muted handle in the theme's muted colour. Each ring is
-- one torus. The caller has set the pass to the workspace frame and saves and restores its state.
local theme = require '@lunette-contracts/theme'
local geometry = require '@lunette-plugins/manipulation/gizmo-geometry'

local drawing = {}

-- The conventional colours of the x, y, and z axes.
local AXES: { { number } } = {
  { 0.89, 0.27, 0.32, 1 },
  { 0.48, 0.78, 0.27, 1 },
  { 0.27, 0.52, 0.94, 1 },
}
-- How far towards white a lit handle's colour moves.
local LIGHTEN = 0.5
-- The scale handle's cube, as a fraction of its ball's diameter.
local CUBE = 0.8
-- The segments around a ring and around its tube.
local RING_SEGMENTS, TUBE_SEGMENTS = 48, 6

local function colorOf(
  which: geometry.Handle,
  colors: theme.Colors,
  lit: boolean,
  muted: boolean
): (number, number, number, number)
  local color: { read [number]: number } = if muted
    then colors.muted
    elseif which.kind == 'scale' then colors.ink
    elseif which.kind == 'done' then colors.success
    else AXES[which.axis]
  local r, g, b, a = color[1], color[2], color[3], color[4] or 1
  if lit then
    r, g, b = r + (1 - r) * LIGHTEN, g + (1 - g) * LIGHTEN, b + (1 - b) * LIGHTEN
  end
  return r, g, b, a
end

-- A transform at the centre with the placement's axes, scaled.
local function oriented(placement: geometry.Placement, centre: vector, x: number, y: number, z: number): Mat4
  local axes = placement.axes
  -- A target matrix points its -z at its destination, so the third axis points away from it.
  local turn = lovr.math.mat4():target(vector.zero, -axes[3], axes[2])
  return lovr.math.mat4():translate(centre):mul(turn):scale(x, y, z)
end

local function drawShape(pass: Pass, placement: geometry.Placement, which: geometry.Handle, colors: theme.Colors): ()
  local shape = geometry.shape(placement, which)
  if shape.kind == 'arrow' then
    pass:capsule(shape.from, shape.neck, shape.radius)
    pass:cone(shape.neck, shape.tip, shape.head)
  elseif shape.kind == 'square' then
    local side = shape.half * 2
    local normal = vector.cross(shape.u, shape.v)
    local turn = lovr.math.mat4():target(vector.zero, -normal, shape.v)
    pass:plane(lovr.math.mat4():translate(shape.centre):mul(turn):scale(side, side, 1))
  elseif shape.kind == 'ring' then
    -- A torus lies in its transform's x and y, and is as wide as its x scale and as thick as its z scale.
    local normal = vector.cross(shape.u, shape.v)
    local turn = lovr.math.mat4():target(vector.zero, -normal, shape.v)
    local width, thickness = shape.radius * 2, shape.thickness * 2
    pass:torus(
      lovr.math.mat4():translate(shape.centre):mul(turn):scale(width, width, thickness),
      RING_SEGMENTS,
      TUBE_SEGMENTS
    )
  elseif which.kind == 'scale' then
    local side = shape.radius * 2 * CUBE
    pass:box(oriented(placement, shape.centre, side, side, side))
  else
    local radius = shape.radius
    pass:sphere(shape.centre.x, shape.centre.y, shape.centre.z, radius)
    -- A check mark stands in front of the ball, in the plane of the first two axes.
    local axes = placement.axes
    local front = shape.centre + axes[3] * radius
    local function at(x: number, y: number): vector
      return front + (axes[1] * x + axes[2] * y) * radius
    end
    local ink = colors.surface
    pass:setColor(ink[1], ink[2], ink[3], ink[4] or 1)
    local stroke = radius * 0.12
    pass:capsule(at(-0.5, 0), at(-0.15, -0.4), stroke)
    pass:capsule(at(-0.15, -0.4), at(0.5, 0.4), stroke)
  end
end

-- Draws every handle of a placement, lighter where `lit` holds it. The rings draw first and leave depth unwritten, so
-- a ring seen edge on, which crosses the gizmo as a line, never hides an arrow, and the other handles still hide
-- behind content in front of them.
function drawing.draw(
  pass: Pass,
  placement: geometry.Placement,
  lit: { [geometry.Handle]: boolean },
  colors: theme.Colors
): ()
  pass:setDepthWrite(false)
  for _, which in geometry.HANDLES do
    if which.kind == 'turn' then
      pass:setColor(colorOf(which, colors, lit[which] == true, geometry.muted(placement, which)))
      drawShape(pass, placement, which, colors)
    end
  end
  pass:setDepthWrite(true)
  for _, which in geometry.HANDLES do
    if which.kind ~= 'turn' and geometry.visible(placement, which) then
      pass:setColor(colorOf(which, colors, lit[which] == true, geometry.muted(placement, which)))
      drawShape(pass, placement, which, colors)
    end
  end
end

return drawing
