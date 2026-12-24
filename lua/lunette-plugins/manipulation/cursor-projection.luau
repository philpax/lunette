-- Cursor projection for a cursor whose ray starts at the head: maps between a point on a panel, held in the panel's
-- pixel coordinates, and the world, and between a runtime-space direction and a direction in the workspace frame, held
-- as yaw and pitch. Pixel coordinates run from the panel's top-left corner, x rightward and y downward, along the
-- panel's surface, so they follow a curved panel's arc. Every function takes poses, frames, and sizes from its caller
-- and answers new values that the caller owns. The library reads no device, caches nothing, and acquires no resources.
-- docs/development/ui/manipulation.md#cursor specifies the cursor that uses it.
local vocabulary = require '@lunette-contracts/vocabulary'
local curved = require '@lunette-plugins/graphics/curved-surface'

local projection = {}

-- A panel's geometry in runtime space: the pose of its centre, its size in metres, its cylindrical curve and the axis
-- it bends about, and the size in metres of one of its pixels.
export type Panel = {
  read pose: Mat4,
  read width: number,
  read height: number,
  read curve: number,
  read curveAxis: number,
  read pixel: number,
}

-- A direction in the workspace frame. Yaw turns rightward from the frame's forward about its up, and pitch turns
-- upward from the level, both in radians.
export type Direction = {
  read yaw: number,
  read pitch: number,
}

-- The size of a pixel on a toolkit panel, as a length of its layout. A toolkit panel's content size is in layout
-- units, which have no pixels, so a millimetre of layout stands for one, which is about the size of a window's logical
-- pixel at the default density.
projection.LAYOUT_PIXEL = 0.001

-- The size of a pixel on a surface that reports no content size, in metres.
projection.SURFACE_PIXEL = 0.001

-- The steepest pitch that turning reaches, short of the frame's up and down, where yaw has no meaning. A direction
-- taken from a vector keeps its exact pitch, so a cursor that leaves a panel steeper than this stays where it left.
projection.PITCH_LIMIT = 1.5

-- The panel geometry of a surface, in runtime space through the workspace frame that its pose is given in, or nil for
-- a surface without a pose and a size. A window panel's and a monitor mirror's pixel is its logical pixel; a toolkit
-- panel's is `LAYOUT_PIXEL` of its layout, and any other surface's is `SURFACE_PIXEL`.
function projection.panelOf(surface: vocabulary.Surface, frame: Mat4): Panel?
  local pose, width, height = surface.pose, surface.width, surface.height
  if not pose or not width or not height or not (width > 0) or not (height > 0) then
    return nil
  end
  local content = surface.contentWidth
  local pixel = projection.SURFACE_PIXEL
  if content and content > 0 then
    pixel = if surface.kind == 'window' or surface.kind == 'monitor'
      then width / content
      else width / content * projection.LAYOUT_PIXEL
  end
  return {
    pose = lovr.math.newMat4(frame):mul(pose),
    width = width,
    height = height,
    curve = surface.curve or 0,
    curveAxis = surface.curveAxis or 0,
    pixel = pixel,
  }
end

local function shape(panel: Panel): curved.Surface
  return curved.surface(panel.width, panel.height, panel.curve, panel.curveAxis)
end

-- The panel's extent in its pixels.
function projection.extent(panel: Panel): (number, number)
  return panel.width / panel.pixel, panel.height / panel.pixel
end

-- The world point at a pixel of the panel. A pixel beyond the panel's edges continues its surface.
function projection.pointOf(panel: Panel, x: number, y: number): vector
  local px, py, pz = curved.point(shape(panel), x * panel.pixel, y * panel.pixel)
  local wx, wy, wz = panel.pose:mul(px, py, pz, 1)
  return vector.pack(wx, wy, wz)
end

-- The pixel of the panel at a world point on or near its surface.
function projection.pixelOf(panel: Panel, point: vector): (number, number)
  local lx, ly, lz = lovr.math.mat4(panel.pose):invert():mul(point.x, point.y, point.z, 1)
  local u, v = curved.toPanel(shape(panel), lx, ly, lz)
  return u / panel.pixel, v / panel.pixel
end

-- The fraction of a pixel motion from a pixel that stays on the panel: 1 when the motion ends on it, the fraction at
-- which it crosses an edge otherwise, and 0 from a pixel already off the panel.
function projection.exit(panel: Panel, x: number, y: number, dx: number, dy: number): number
  local width, height = projection.extent(panel)
  if not (x >= 0 and y >= 0 and x <= width and y <= height) then
    return 0
  end
  local fraction = 1
  if dx > 0 then
    fraction = math.min(fraction, (width - x) / dx)
  elseif dx < 0 then
    fraction = math.min(fraction, -x / dx)
  end
  if dy > 0 then
    fraction = math.min(fraction, (height - y) / dy)
  elseif dy < 0 then
    fraction = math.min(fraction, -y / dy)
  end
  return math.max(0, fraction)
end

-- A unit vector in the workspace frame along a direction.
function projection.vectorOf(direction: Direction): vector
  local cosine = math.cos(direction.pitch)
  return vector.pack(math.sin(direction.yaw) * cosine, math.sin(direction.pitch), -math.cos(direction.yaw) * cosine)
end

-- The direction of a nonzero vector in the workspace frame.
function projection.directionOf(along: vector): Direction
  local length = vector.magnitude(along)
  return table.freeze {
    yaw = math.atan2(along.x, -along.z),
    pitch = math.asin(math.clamp(along.y / length, -1, 1)),
  }
end

-- A runtime-space unit vector along a direction in the workspace frame.
function projection.toRuntime(frame: Mat4, direction: Direction): vector
  local inFrame = projection.vectorOf(direction)
  local x, y, z = frame:mul(inFrame.x, inFrame.y, inFrame.z, 0)
  return vector.normalize(vector.pack(x, y, z))
end

-- The direction in the workspace frame of a nonzero runtime-space vector.
function projection.fromRuntime(frame: Mat4, along: vector): Direction
  local x, y, z = lovr.math.mat4(frame):invert():mul(along.x, along.y, along.z, 0)
  return projection.directionOf(vector.pack(x, y, z))
end

-- Turns a direction by a yaw and a pitch in radians. The turn holds the pitch within the limit, and a direction already
-- steeper turns only towards the level, so the turn never moves it with a jump.
function projection.turn(direction: Direction, yaw: number, pitch: number): Direction
  local limit = projection.PITCH_LIMIT
  return table.freeze {
    yaw = direction.yaw + yaw,
    pitch = math.clamp(direction.pitch + pitch, math.min(-limit, direction.pitch), math.max(limit, direction.pitch)),
  }
end

-- The pose of a ray in runtime space from an origin along a direction in the workspace frame: its -Z axis lies along
-- the direction, and its right axis lies level in the frame, so the ray has no roll.
function projection.pose(frame: Mat4, origin: vector, direction: Direction): Mat4
  local x, y, z = lovr.math.mat4(frame):invert():mul(origin.x, origin.y, origin.z, 1)
  local pose = lovr.math.newMat4(frame):translate(x, y, z)
  return pose:rotate(-direction.yaw, 0, 1, 0):rotate(direction.pitch, 1, 0, 0)
end

return projection
