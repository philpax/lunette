-- Where a ray or a point meets a gizmo's handles.
local layout = require './layout'

local hits = {}

type Handle = layout.Handle
type Placement = layout.Placement
type Shape = layout.Shape

-- A ray within this of parallel to a plane meets it too far away to hit.
local PARALLEL = 1e-3

-- A fingertip lands on a handle within at least this many metres of it. A handle subtends a constant angle at the
-- head, so within reach of the hand it is only millimetres thick, which a fingertip cannot find. Headset trials tune it.
hits.TOUCH_REACH = 0.01

-- The distance along a ray with a unit direction to its point nearest the segment from `a` to `b`, never behind the
-- origin, and the distance between the ray and the segment there.
local function nearSegment(origin: vector, direction: vector, a: vector, b: vector): (number, number)
  local along = b - a
  local offset = origin - a
  local length = vector.dot(along, along)
  local c, f = vector.dot(direction, offset), vector.dot(along, offset)
  local s, t
  if length < 1e-12 then
    s, t = math.max(-c, 0), 0
  else
    local b12 = vector.dot(direction, along)
    local denominator = length - b12 * b12
    s = if denominator > 1e-12 then math.max((b12 * f - c * length) / denominator, 0) else 0
    t = (b12 * s + f) / length
    if t < 0 then
      s, t = math.max(-c, 0), 0
    elseif t > 1 then
      s, t = math.max(b12 - c, 0), 1
    end
  end
  return s, vector.magnitude(origin + direction * s - (a + along * t))
end

-- The distance along a ray with a unit direction to where it meets the plane through `point` with the unit normal,
-- or nil for a ray parallel to it or pointing away.
function hits.onPlane(origin: vector, direction: vector, point: vector, normal: vector): number?
  local facingNormal = vector.dot(direction, normal)
  if math.abs(facingNormal) < PARALLEL then
    return nil
  end
  local distance = vector.dot(point - origin, normal) / facingNormal
  return if distance >= 0 then distance else nil
end

-- The nearer of a ray's distance so far and a distance `along` it, where the ray, given by its start and direction in
-- a ring's plane and its height and rate along the ring's normal, passes within `reach` of the ring's circle.
local function nearerOnRing(
  flat: vector,
  run: vector,
  height: number,
  rate: number,
  radius: number,
  reach: number,
  along: number,
  best: number?
): number?
  if along < 0 or (best and along >= best) then
    return best
  end
  local radial = vector.magnitude(flat + run * along) - radius
  local lifted = height + rate * along
  return if radial * radial + lifted * lifted <= reach * reach then along else best
end

-- The distance along a ray with a unit direction to where it passes within a ring's reach of its circle, or nil where
-- it misses. The nearest approach is sought where the ray crosses the ring's plane and beside that crossing, where it
-- crosses the cylinder through the circle, and where it passes nearest the ring's axis, which together cover a ray
-- seen through the ring and one that runs along its plane.
local function ringHit(shape: Shape, origin: vector, direction: vector): number?
  assert(shape.kind == 'ring', 'gizmo: a ring hit takes a ring')
  local normal = vector.cross(shape.u, shape.v)
  local radius, reach = shape.radius, shape.reach
  local offset = origin - shape.centre
  local height, rate = vector.dot(offset, normal), vector.dot(direction, normal)
  local flat, run = offset - normal * height, direction - normal * rate
  local best: number? = nil
  if math.abs(rate) > 1e-9 then
    local crossing = -height / rate
    best = nearerOnRing(flat, run, height, rate, radius, reach, crossing, best)
    -- Beside the crossing, the distance from the circle is nearly that of two straight lines, which a ray at a slant
    -- to the plane passes nearest away from the crossing.
    local at = flat + run * crossing
    local apart = vector.magnitude(at)
    if apart > 1e-9 then
      local outward = vector.dot(at / apart, run)
      local radial = apart - radius
      local slope = outward * outward + rate * rate
      best = nearerOnRing(flat, run, height, rate, radius, reach, crossing - radial * outward / slope, best)
    end
  end
  local squared = vector.dot(run, run)
  if squared > 1e-12 then
    local b = vector.dot(flat, run)
    best = nearerOnRing(flat, run, height, rate, radius, reach, -b / squared, best)
    local discriminant = b * b - squared * (vector.dot(flat, flat) - radius * radius)
    if discriminant >= 0 then
      local root = math.sqrt(discriminant)
      best = nearerOnRing(flat, run, height, rate, radius, reach, (-b - root) / squared, best)
      best = nearerOnRing(flat, run, height, rate, radius, reach, (-b + root) / squared, best)
    end
  end
  return best
end

-- The distance along a ray with a unit direction to where it meets a handle's shape, or nil where it misses.
local function rayHit(shape: Shape, origin: vector, direction: vector): number?
  if shape.kind == 'arrow' then
    local distance, apart = nearSegment(origin, direction, shape.from, shape.tip)
    return if apart <= shape.reach then distance else nil
  elseif shape.kind == 'square' then
    local normal = vector.cross(shape.u, shape.v)
    local distance = hits.onPlane(origin, direction, shape.centre, normal)
    if distance == nil then
      return nil
    end
    local offset = origin + direction * distance - shape.centre
    local reach = shape.half
    return if math.abs(vector.dot(offset, shape.u)) <= reach and math.abs(vector.dot(offset, shape.v)) <= reach
      then distance
      else nil
  elseif shape.kind == 'ring' then
    return ringHit(shape, origin, direction)
  end
  local offset = shape.centre - origin
  local along = vector.dot(offset, direction)
  local apart = vector.magnitude(offset - direction * along)
  if along < 0 or apart > shape.reach then
    return nil
  end
  return along - math.sqrt(shape.reach * shape.reach - apart * apart)
end

-- The handle that a ray with a unit direction meets nearest its origin, and the distance to it, or nil. A ring is met
-- only where the ray meets no other handle, because the rings are the largest handles and cross in front of the
-- arrow that points at the viewer. A muted handle takes no hit.
function hits.hit(placement: Placement, origin: vector, direction: vector): (Handle?, number?)
  local found: Handle?, nearest: number? = nil, nil
  local ring: Handle?, ringNearest: number? = nil, nil
  for _, which in layout.HANDLES do
    local distance = if not layout.visible(placement, which) or layout.muted(placement, which)
      then nil
      else rayHit(layout.shape(placement, which), origin, direction)
    if distance == nil then
      continue
    elseif which.kind == 'turn' then
      if ringNearest == nil or distance < ringNearest then
        ring, ringNearest = which, distance
      end
    elseif nearest == nil or distance < nearest then
      found, nearest = which, distance
    end
  end
  if found then
    return found, nearest
  end
  return ring, ringNearest
end

-- How far a point lies from a handle's shape, zero inside it. A `floor` widens the reach of a handle whose own is
-- narrower, in metres.
function hits.apartFrom(shape: Shape, point: vector, floor: number?): number
  local least = floor or 0
  local reach = math.max(shape.reach, least)
  if shape.kind == 'arrow' then
    local along = shape.tip - shape.from
    local t = math.clamp(vector.dot(point - shape.from, along) / vector.dot(along, along), 0, 1)
    return math.max(vector.magnitude(point - (shape.from + along * t)) - reach, 0)
  elseif shape.kind == 'square' then
    local offset = point - shape.centre
    local normal = vector.cross(shape.u, shape.v)
    local half = math.max(shape.half, least)
    local outU = math.max(math.abs(vector.dot(offset, shape.u)) - half, 0)
    local outV = math.max(math.abs(vector.dot(offset, shape.v)) - half, 0)
    local outN = math.max(math.abs(vector.dot(offset, normal)) - reach, 0)
    return math.sqrt(outU * outU + outV * outV + outN * outN)
  elseif shape.kind == 'ring' then
    local offset = point - shape.centre
    local x, y = vector.dot(offset, shape.u), vector.dot(offset, shape.v)
    local height = vector.dot(offset, vector.cross(shape.u, shape.v))
    local radial = math.sqrt(x * x + y * y) - shape.radius
    return math.max(math.sqrt(radial * radial + height * height) - reach, 0)
  end
  return math.max(vector.magnitude(point - shape.centre) - reach, 0)
end

-- The first handle that a point, such as a fingertip, lies within the touch reach of, or nil. A muted handle takes no
-- touch.
function hits.touch(placement: Placement, point: vector): Handle?
  for _, which in layout.HANDLES do
    if
      layout.visible(placement, which)
      and not layout.muted(placement, which)
      and hits.apartFrom(layout.shape(placement, which), point, hits.TOUCH_REACH) == 0
    then
      return which
    end
  end
  return nil
end

-- How far a point lies from every handle, so a fingertip near the gizmo stands its hand's ray down.
function hits.distance(placement: Placement, point: vector): number
  local nearest = math.huge
  for _, which in layout.HANDLES do
    if layout.visible(placement, which) then
      nearest = math.min(nearest, hits.apartFrom(layout.shape(placement, which), point))
    end
  end
  return nearest
end

return table.freeze(hits)
