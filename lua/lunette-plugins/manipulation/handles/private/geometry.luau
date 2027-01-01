-- The geometry of the frame around a panel: where its edges, corners, and scale handle lie in the panel's coordinates,
-- which region a point falls in, the content size that a drag from one point to another gives, and the factor that a drag
-- of the scale handle gives. Panel coordinates are metres from the panel's top-left corner, x right and y down, measured
-- along the arc of a curved panel. The frame lies outside the panel and below the surfaces attached to its bottom edge,
-- such as a titlebar. A shape's built geometry holds what hit tests and drawing reuse while the shape stays the same.

local curved = require '@lunette-plugins/graphics/curved-surface'
local facing = require '@lunette-plugins/manipulation/facing'
local interaction = require '@lunette-contracts/interaction'

local geometry = {}

export type Region =
  'left'
  | 'right'
  | 'top'
  | 'bottom'
  | 'top-left'
  | 'top-right'
  | 'bottom-left'
  | 'bottom-right'
  | 'scale'

-- A panel's frame: the panel's size in metres, its bend, how far the attached surfaces hang below it, the frame's
-- thickness, and whether the panel resizes. A panel that does not resize has only the scale handle.
export type Shape = {
  read width: number,
  read height: number,
  read curve: number,
  read axis: number,
  read below: number,
  read band: number,
  read resizable: boolean,
}

type ResizeEdges = interaction.ResizeEdges

-- What a shape's hit tests and drawing reuse: the plane or cylinder of the panel, the frame's edges as points in the
-- panel's frame, and the scale handle's centre there.
export type Built = {
  read surface: curved.Surface,
  read lines: { read [number]: { read [number]: vector } },
  read handle: vector,
  -- The radius about the panel's centre that holds the whole frame and the margin around it.
  read radius: number,
}

-- The straight line that the pressed point of the scale handle follows as the panel scales about its top-left corner,
-- in the panel's frame: the eye's view of the point, the line's unit direction, and the distance that doubles the panel.
export type Track = {
  read view: facing.View,
  read along: vector,
  read length: number,
}

-- The scale handle's diameter in frame thicknesses, a little more than the frame's own, which a hit and the drawing
-- share.
local SCALE_DIAMETER = 1.25
-- The radius of the drawn outline in frame thicknesses. The frame takes hits over its whole thickness, and draws a thin
-- line against the panel's edge.
geometry.LINE = 1 / 8
-- How far a corner reaches along the edges that meet there, in frame thicknesses, and as a share of the edge at most. The
-- scale handle covers most of the bottom-right corner itself.
local CORNER, CORNER_SHARE = 3, 0.25
-- How far around the frame a pointer still counts as on its way to a handle, in frame thicknesses.
local NEARBY = 2
-- The least factor that a drag of the scale handle gives, for a pointer at or beyond the still corner.
local LEAST_FACTOR = 1e-3

-- Which way each region moves the panel's edges: -1 moves the left or top edge, 1 the right or bottom edge, and 0 leaves
-- the dimension alone.
local DIRECTIONS: { [Region]: { number } } = {
  left = { -1, 0 },
  right = { 1, 0 },
  top = { 0, -1 },
  bottom = { 0, 1 },
  ['top-left'] = { -1, -1 },
  ['top-right'] = { 1, -1 },
  ['bottom-left'] = { -1, 1 },
  ['bottom-right'] = { 1, 1 },
  scale = { 1, 1 },
}

-- The edges of the panel that a drag of a region moves, while the opposite ones stay in place.
function geometry.edges(region: Region): ResizeEdges
  local direction = DIRECTIONS[region]
  local horizontal: ('left' | 'right')? = if direction[1] < 0 then 'left' elseif direction[1] > 0 then 'right' else nil
  local vertical: ('top' | 'bottom')? = if direction[2] < 0 then 'top' elseif direction[2] > 0 then 'bottom' else nil
  return table.freeze { horizontal = horizontal, vertical = vertical }
end

-- The bottom of the frame's inner edge: the panel's bottom edge, or the bottom of what hangs below it.
local function bottom(shape: Shape): number
  return shape.height + shape.below
end

-- The scale handle's centre and radius, beyond the bottom-right corner of the drawn outline along the diagonal.
function geometry.scaleHandle(shape: Shape): (number, number, number)
  local radius = shape.band * SCALE_DIAMETER / 2
  local offset = 2 * geometry.LINE * shape.band + radius
  return shape.width + offset, bottom(shape) + offset, radius
end

-- The region of the frame that a point in panel coordinates falls in, or nil inside the panel, below it where an
-- attached surface hangs, or outside the frame.
function geometry.region(shape: Shape, u: number, v: number): Region?
  local x, y, radius = geometry.scaleHandle(shape)
  if (u - x) ^ 2 + (v - y) ^ 2 <= radius * radius then
    return 'scale'
  end
  if not shape.resizable then
    return nil
  end
  local band, width, low = shape.band, shape.width, bottom(shape)
  local column = if u >= -band and u < 0 then -1 elseif u > width and u <= width + band then 1 else 0
  local row = if v >= -band and v < 0 then -1 elseif v > low and v <= low + band then 1 else 0
  local inside = (column ~= 0 or (u >= 0 and u <= width)) and (row ~= 0 or (v >= 0 and v <= low))
  if not inside or (column == 0 and row == 0) then
    return nil
  end
  if column == 0 then
    local reach = math.min(band * CORNER, width * CORNER_SHARE)
    column = if u < reach then -1 elseif u > width - reach then 1 else 0
  elseif row == 0 then
    local reach = math.min(band * CORNER, low * CORNER_SHARE)
    row = if v < reach then -1 elseif v > low - reach then 1 else 0
  end
  if column == 0 then
    return if row < 0 then 'top' else 'bottom'
  elseif row == 0 then
    return if column < 0 then 'left' else 'right'
  end
  return ((if row < 0 then 'top-' else 'bottom-') .. (if column < 0 then 'left' else 'right')) :: Region
end

-- Whether a point in panel coordinates lies on the way from the panel to its handles: outside the panel, and within a
-- margin of the box that holds the frame and the scale handle.
function geometry.nearby(shape: Shape, u: number, v: number): boolean
  local x, y, radius = geometry.scaleHandle(shape)
  local margin = shape.band * NEARBY
  local outside = u < 0 or u > shape.width or v < 0 or v > bottom(shape)
  return outside
    and u >= -shape.band - margin
    and u <= x + radius + margin
    and v >= -shape.band - margin
    and v <= y + radius + margin
end

-- The panel coordinates where a ray in the panel's frame meets the panel's plane or cylinder, which extends beyond its
-- edges, and the distance along the ray.
function geometry.hit(shape: Shape, built: Built, origin: vector, direction: vector): (number?, number?, number?)
  -- A flat frame, like a flat panel, answers only rays from in front.
  if shape.curve == 0 and direction.z >= 0 then
    return nil, nil, nil
  end
  return curved.ray(built.surface, origin, direction, false)
end

-- The content size that a drag of a resize region from one point to another gives, from the content size and the
-- content units per metre at the start. The opposite edge stays in place, so the dragged edge follows the pointer when the
-- content changes by the pointer's travel.
function geometry.resize(
  region: Region,
  from: vector,
  to: vector,
  content: { read width: number, read height: number },
  density: number
): (number, number)
  local direction = DIRECTIONS[region]
  local travel = to - from
  return content.width + direction[1] * travel.x * density, content.height + direction[2] * travel.y * density
end

-- The track of a press of the scale handle at a point in panel coordinates, for an eye in the panel's frame, or nil for
-- an eye at the point. The panel's far corner, which what hangs below the panel moves with it, leaves the top-left corner
-- along the chord between them, and the handle keeps its place beside that corner.
function geometry.track(shape: Shape, built: Built, from: vector, eye: vector): Track?
  local corner = geometry.place(built.surface, vector.create(shape.width, bottom(shape), 0))
  local chord = corner - geometry.place(built.surface, vector.zero)
  local length = vector.magnitude(chord)
  local view = facing.view(geometry.place(built.surface, from), eye)
  if view == nil or length < 1e-6 then
    return nil
  end
  return table.freeze { view = view, along = chord / length, length = length }
end

-- The factor by which a drag of the scale handle scales the panel, for a ray with a unit direction in the panel's frame
-- at the start: the one that puts the pressed point where the ray passes nearest to its track.
function geometry.scale(track: Track, origin: vector, direction: vector): number
  local travel = facing.rayOnLine(track.view, track.along, origin, direction) - track.view.pivot
  return math.max(1 + vector.dot(travel, track.along) / track.length, LEAST_FACTOR)
end

-- The points of the frame's edges in panel coordinates, as lines from one point to the next, which a curved panel
-- divides into `segments` pieces along its arc. The lines lie against the panel's edges, at their own radius from them.
function geometry.outline(shape: Shape, segments: number): { { vector } }
  local out = shape.band * geometry.LINE
  local left, right = -out, shape.width + out
  local top, low = -out, bottom(shape) + out
  local function line(fromU: number, fromV: number, toU: number, toV: number): { vector }
    local points: { vector } = {}
    local count = if shape.curve == 0 then 1 else segments
    for index = 0, count do
      local t = index / count
      points[#points + 1] = vector.create(fromU + (toU - fromU) * t, fromV + (toV - fromV) * t, 0)
    end
    return points
  end
  return {
    line(left, top, right, top),
    line(right, top, right, low),
    line(right, low, left, low),
    line(left, low, left, top),
  }
end

-- The position in the panel's frame of a point in panel coordinates, on the panel's plane or cylinder.
function geometry.place(surface: curved.Surface, point: vector): vector
  local x, y, z = curved.point(surface, point.x, point.y)
  return vector.create(x, y, z)
end

-- Builds what the shape's hit tests and drawing reuse, with each curved edge in `segments` pieces.
function geometry.build(shape: Shape, segments: number): Built
  local surface = curved.surface(shape.width, shape.height, shape.curve, shape.axis)
  local lines: { { vector } } = {}
  for index, line in geometry.outline(shape, segments) do
    local placed: { vector } = {}
    for position, point in line do
      placed[position] = geometry.place(surface, point)
    end
    lines[index] = placed
  end
  local u, v, handleRadius = geometry.scaleHandle(shape)
  -- The scale handle is the farthest part of the frame, measured along the surface, which a bend only shortens.
  local reach = math.sqrt((u - shape.width / 2) ^ 2 + (v - shape.height / 2) ^ 2) + handleRadius + shape.band * NEARBY
  return table.freeze {
    surface = surface,
    lines = lines,
    handle = geometry.place(surface, vector.create(u, v, 0)),
    radius = reach,
  }
end

-- Whether two shapes are the same, so a frame keeps the geometry built for the first.
function geometry.same(first: Shape, second: Shape): boolean
  return first.width == second.width
    and first.height == second.height
    and first.curve == second.curve
    and first.axis == second.axis
    and first.below == second.below
    and first.band == second.band
    and first.resizable == second.resizable
end

return geometry
