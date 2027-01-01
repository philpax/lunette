-- Covers lua/lunette-plugins/graphics/curved-surface.luau: the cylinder maths both panel families share.

local testing = require '@testing'
local expect = testing.expect
local vocabulary = require '@lunette-contracts/vocabulary'
local curved = require '../curved-surface'

local test = testing.suite()

local function surface(width: number, height: number, curve: number, axis: number): curved.Surface
  return curved.surface(width, height, curve, axis)
end

test('a flat panel maps the panel frame around its centre', function()
  local flat = surface(2, 1, 0, 0)
  local u, v, elevation = curved.toPanel(flat, 0, 0, 0.1)
  expect.near(u, 1, 1e-9, 'the horizontal centre')
  expect.near(v, 0.5, 1e-9, 'the vertical centre')
  expect.near(elevation, 0.1, 1e-9, 'the elevation')
  local hitU, hitV = curved.ray(flat, vector.pack(0.5, 0.25, 1), vector.pack(0, 0, -1), true)
  expect.near(hitU, 1.5, 1e-9, 'the hit x')
  expect.near(hitV, 0.25, 1e-9, 'the hit y')
  expect.falsy((curved.ray(flat, vector.pack(3, 0, 1), vector.pack(0, 0, -1), true)), 'a bounded miss')
  expect.truthy((curved.ray(flat, vector.pack(3, 0, 1), vector.pack(0, 0, -1), false)), 'an unbounded hit')
end)

test('a point on the cylinder maps to its arc coordinate', function()
  local curve = 1
  local cylinder = surface(2, 1, curve, 0)
  local radius = 1 / curve
  local angle = 0.4
  local u, v = curved.toPanel(cylinder, radius * math.sin(angle), 0, radius - radius * math.cos(angle))
  expect.near(u, 1 + angle / curve, 1e-9, 'the arc coordinate')
  expect.near(v, 0.5, 1e-9, 'the vertical coordinate')
end)

test('both curve signs hit the half of the cylinder that holds the panel', function()
  for _, curve in { 1, -1 } do
    local bent = surface(2, 1, curve, 0)
    local u, v, distance = curved.ray(bent, vector.pack(0, 0, 1), vector.pack(0, 0, -1), true)
    expect.near(u, 1, 1e-9, `the centre of curve {curve}`)
    expect.near(v, 0.5, 1e-9, `the mid-height of curve {curve}`)
    expect.near(distance, 1, 1e-9, `the distance of curve {curve}`)
  end
end)

test('a back-face hit reaches the far side', function()
  local bent = surface(2, 1, 1, 0)
  local front = curved.ray(bent, vector.pack(0, 0, -1), vector.pack(0, 0, 1), true)
  expect.falsy(front, 'the near side refuses a ray from behind')
  expect.truthy(curved.ray(bent, vector.pack(0, 0, -1), vector.pack(0, 0, 1), true, true), 'the back face')
end)

test('the frame follows the arc and turns about the axis', function()
  local bent = surface(2, 1, 1, 0)
  local centre = curved.frame(bent, 1, 0.5, 0)
  local x, y, z = centre:getPosition()
  expect.near(x, 0, 1e-9, 'the centre x')
  expect.near(y, 0, 1e-9, 'the centre y')
  expect.near(z, 0, 1e-9, 'the centre z')
  local angle = 0.5
  local radius = 1
  local edge = curved.frame(bent, 1 + angle, 0.5, 0)
  local ex, _, ez = edge:getPosition()
  expect.near(ex, radius * math.sin(angle), 1e-6, 'the edge x')
  expect.near(ez, radius - radius * math.cos(angle), 1e-6, 'the edge z')
end)

test('point and frame agree for flat, signed, and tilted surfaces', function()
  local points = { { 0, 0 }, { 1, 0.5 }, { 2, 1 }, { 0.25, 0.75 } }
  for _, axis in { 0, math.pi / 4, math.pi / 2 } do
    for _, curve in { 0, 1, -1 } do
      local bent = surface(2, 1, curve, axis)
      for _, at in points do
        local where = `curve {curve}, axis {axis}, point {at[1]},{at[2]}`
        local px, py, pz, nx, ny, nz = curved.point(bent, at[1], at[2])
        local frame = curved.frame(bent, at[1], at[2], 0)
        local fx, fy, fz = frame:getPosition()
        -- LÖVR matrices hold single-precision floats, so the frame agrees with the closed form to that precision.
        expect.near(fx, px, 1e-6, where .. ': x')
        expect.near(fy, py, 1e-6, where .. ': y')
        expect.near(fz, pz, 1e-6, where .. ': z')
        local dx, dy, dz = frame:mul(0, 0, 1, 0)
        expect.near(dx, nx, 1e-6, where .. ': normal x')
        expect.near(dy, ny, 1e-6, where .. ': normal y')
        expect.near(dz, nz, 1e-6, where .. ': normal z')
        expect.near(math.sqrt(nx * nx + ny * ny + nz * nz), 1, 1e-9, where .. ': unit normal')
      end
    end
  end
end)

test('a flat surface ignores its axis', function()
  for _, axis in { 0, math.pi / 4, math.pi / 2 } do
    local flat = surface(2, 1, 0, axis)
    local x, y, z, nx, ny, nz = curved.point(flat, 1.5, 0.25)
    expect.near(x, 0.5, 1e-9, 'the plane x')
    expect.near(y, 0.25, 1e-9, 'the plane y')
    expect.near(z, 0, 1e-9, 'the plane z')
    expect.equal(nx, 0, 'the normal x')
    expect.equal(ny, 0, 'the normal y')
    expect.equal(nz, 1, 'the normal z')
  end
end)

test('bend and panel coordinates round-trip', function()
  local points = { { 0, 0 }, { 1, 0.5 }, { 2, 1 }, { -0.05, 1.05 } }
  for _, axis in { 0, math.pi / 4, math.pi / 2 } do
    for _, curve in { 0, 1, -1 } do
      local bent = surface(2, 1, curve, axis)
      for _, at in points do
        local a, b = curved.bendOf(bent, at[1], at[2])
        local u, v = curved.panelOf(bent, a, b)
        expect.near(u, at[1], 1e-9, 'the panel u')
        expect.near(v, at[2], 1e-9, 'the panel v')
      end
    end
  end
end)

test('the axis normalises into the control range', function()
  expect.equal(curved.normalizeAxis(0), 0, 'zero')
  expect.near(curved.normalizeAxis(math.pi), math.pi, 1e-12, 'a half turn')
  expect.near(curved.normalizeAxis(-math.pi), math.pi, 1e-12, 'a half turn from below')
  expect.near(curved.normalizeAxis(math.pi + 0.1), -math.pi + 0.1, 1e-12, 'just past a half turn')
  expect.near(curved.normalizeAxis(-math.pi - 0.1), math.pi - 0.1, 1e-12, 'just below a half turn')
  expect.equal(curved.normalizeAxis(2 * math.pi), 0, 'a full turn')
  expect.near(curved.normalizeAxis(5), 5 - 2 * math.pi, 1e-12, 'more than a half turn')
  expect.raises(function()
    curved.normalizeAxis(0 / 0)
  end, nil, 'a NaN axis')
  expect.raises(function()
    curved.normalizeAxis(math.huge)
  end, nil, 'an infinite axis')
end)

test('the half-turn clamp is the only limit on how far a panel wraps', function()
  local width, height = 2, 4
  expect.near(curved.across(width, height, 0), 2, 1e-9, 'the width across a vertical axis')
  expect.near(curved.across(width, height, math.pi / 2), 4, 1e-9, 'the height across a horizontal axis')
  expect.near(curved.limit(2), math.pi, 1e-9, 'the curve that wraps half a turn')
  expect.equal(curved.limit(0), math.huge, 'a zero extent has no limit')
  expect.near(curved.halfAngle(2, 10), math.pi, 1e-9, 'a tight curve stops at half a turn')
  expect.near(curved.halfAngle(2, 0.5), 0.5, 1e-9, 'a gentle curve')
  expect.near(curved.curvature(2, 4, 10, 0), math.pi, 1e-9, 'a vertical bend clamps to its width')
  expect.near(curved.curvature(2, 4, 10, math.pi / 2), math.pi / 2, 1e-9, 'a horizontal bend clamps to its height')
  expect.near((curved.curvature(2, 4, -10, 0)), -math.pi, 1e-9, 'the sign survives the clamp')
end)

test('a zero-size panel has no bend', function()
  expect.equal(curved.curvature(0, 0, 1, 0), 1, 'the curve is not clamped')
  expect.equal(curved.halfAngle(0, 1), 0, 'no arc')
  local u = curved.toPanel(surface(0, 0, 1, 0), 0, 0, 0)
  expect.near(u, 0, 1e-9, 'the corner')
  expect.falsy((curved.ray(surface(0, 0, 1, 0), vector.pack(0, 0, 1), vector.pack(0, 0, -1), true)), 'no hit')
end)

test('a ray that meets a panel always reaches its bound, flat or bent and at any scale', function()
  local seed = 7
  local function random(): number
    seed = (seed * 48271) % 2147483647
    return seed / 2147483647 * 2 - 1
  end
  local hits, passed = 0, 0
  for _ = 1, 4000 do
    local width, height = 0.2 + math.abs(random()) * 2, 0.2 + math.abs(random()) * 2
    local curve = if random() > 0 then random() * 4 else 0
    local panel = surface(width, height, curve, random() * math.pi)
    local scale = 0.2 + math.abs(random()) * 3
    local pose = lovr.math
      .newMat4()
      :translate(random() * 3, random() * 3, random() * 3)
      :rotate(random() * math.pi, random(), random(), 1)
      :scale(scale, scale, scale)
    local origin = vector.pack(random() * 4, random() * 4, random() * 4)
    local aim = vector.pack(pose:getPosition()) + vector.pack(random(), random(), random()) * 2 * scale
    local direction = (aim - origin) * (0.1 + math.abs(random()))
    local inverse = lovr.math.newMat4(pose):invert()
    local localOrigin = vector.pack(inverse:mul(origin.x, origin.y, origin.z))
    local localAim = vector.pack(inverse:mul(aim.x, aim.y, aim.z))
    local met = curved.ray(panel, localOrigin, localAim - localOrigin, true, true) ~= nil
    local centre = vector.pack(pose:getPosition())
    local reached = curved.reaches(centre, curved.bound(width, height, scale), origin, direction)
    if met then
      hits += 1
      expect.truthy(reached, 'the bound holds the hit')
    elseif not reached then
      passed += 1
    end
  end
  expect.truthy(hits > 200, `enough rays meet a panel: {hits}`)
  expect.truthy(passed > 200, `and enough pass by: {passed}`)
end)

test('a bound that is not finite leaves the decision to the exact test', function()
  local nan = 0 / 0
  expect.truthy(curved.reaches(vector.pack(nan, 0, 0), 1, vector.zero, vector.pack(0, 0, -1)), 'a centre')
  expect.truthy(curved.reaches(vector.pack(0, 9, 0), math.huge, vector.zero, vector.pack(0, 0, -1)), 'a radius')
end)

test('a kept surface is made again when any of its values changes', function()
  -- The curve wraps the panel more than once, so another curve can be reduced to the same one.
  local held = curved.kept(nil, 1, 0.5, 20, 0.1)
  expect.equal(curved.kept(held, 1, 0.5, 20, 0.1), held, 'the same values keep it')
  for _, values in { { 2, 0.5, 20, 0.1 }, { 1, 0.6, 20, 0.1 }, { 1, 0.5, 3, 0.1 }, { 1, 0.5, 20, 0.2 } } do
    local width, height, curve, axis = table.unpack(values)
    local made, wanted = curved.kept(held, width, height, curve, axis), curved.surface(width, height, curve, axis)
    for _, name in { 'width', 'height', 'curve', 'axis' } do
      expect.equal((made :: any)[name], (wanted :: any)[name], name)
    end
  end
end)

type Edges = vocabulary.ResizeEdges

-- Every set of edges that a resize can move, which includes none.
local EDGES: { Edges } = {}
for _, horizontal in { 'none', 'left', 'right' } do
  for _, vertical in { 'none', 'top', 'bottom' } do
    table.insert(
      EDGES,
      {
        horizontal = if horizontal == 'none' then nil else horizontal,
        vertical = if vertical == 'none' then nil else vertical,
      } :: any
    )
  end
end

-- Flat, bent both ways, about a tilted axis, and wrapped further than the cylinder goes round.
local BENDS = { { 0, 0 }, { 0.9, 0 }, { -0.9, 0 }, { 0.7, 0.6 }, { -1.1, -2 }, { 30, 0.3 } }

local function anchor(edges: Edges, curve: number, axis: number): vocabulary.Anchor
  local pose = lovr.math.newMat4():translate(0.3, 1.4, -1.7):rotate(0.8, 0.3, 1, -0.2)
  return { pose = pose, width = 1.2, height = 0.7, curve = curve, axis = axis, edges = edges }
end

-- The place and the facing, in the frame of the pose, of a point given by its shares of the width and the height.
local function at(pose: Mat4, shape: curved.Surface, x: number, y: number): (vector, vector)
  local px, py, pz, nx, ny, nz = curved.point(shape, x * shape.width, y * shape.height)
  return vector.pack(pose:mul(px, py, pz)), vector.pack(pose:mul(nx, ny, nz, 0))
end

local function together(first: vector, second: vector, label: string): ()
  expect.near(vector.magnitude(first - second), 0, 2e-6, label)
end

test('an anchored panel keeps the opposite edges in place at every size and bend', function()
  for _, bend in BENDS do
    for index, edges in EDGES do
      local held = anchor(edges, bend[1], bend[2])
      local before = curved.surface(held.width, held.height, held.curve, held.axis)
      local x = if edges.horizontal == 'left' then 1 elseif edges.horizontal then 0 else 0.5
      local y = if edges.vertical == 'top' then 1 elseif edges.vertical then 0 else 0.5
      for _, size in { { 1.5, 0.7 }, { 0.4, 0.3 }, { 1.2, 1.1 }, { 2.3, 0.2 } } do
        local label = `curve {bend[1]} about {bend[2]}, edges {index}, {size[1]} by {size[2]}`
        local pose = curved.anchored(held, size[1], size[2], held.curve)
        local after = curved.surface(size[1], size[2], held.curve, held.axis)
        local place, facing = at(held.pose, before, x, y)
        local kept, faces = at(pose, after, x, y)
        together(kept, place, label .. ': the still point')
        together(faces, facing, label .. ': and the way it faces')
        if before.curve == after.curve then
          -- The panel lies on one cylinder, so the whole still edge stays, wherever the size left its length alone.
          for _, share in { 0, 1 } do
            local along = if edges.horizontal and size[2] == held.height then { x, share } else { x, y }
            together((at(pose, after, along[1], along[2])), (at(held.pose, before, along[1], along[2])), label)
          end
        end
      end
    end
  end
end)

test('an anchored panel that keeps its angle as it scales keeps its orientation', function()
  for _, bend in BENDS do
    local held = anchor({ horizontal = 'right', vertical = 'bottom' }, bend[1], bend[2])
    local place = at(held.pose, curved.surface(held.width, held.height, held.curve, held.axis), 0, 0)
    for _, factor in { 0.3, 0.9, 1.7, 3 } do
      local width, height, curve = held.width * factor, held.height * factor, held.curve / factor
      local pose = curved.anchored(held, width, height, curve)
      together((at(pose, curved.surface(width, height, curve, held.axis), 0, 0)), place, 'the still corner')
      local elements, wanted = { pose:unpack(true) }, { held.pose:unpack(true) }
      for index = 1, 12 do
        expect.equal(elements[index], wanted[index], 'the orientation stays, exactly')
      end
    end
  end
end)

test("the anchor's own size gives its exact pose, although the size was computed again", function()
  for _, bend in BENDS do
    for _, edges in EDGES do
      local held = anchor(edges, bend[1], bend[2])
      local density = 1201 / 0.77
      local pose = curved.anchored(held, held.width * density / density, held.height / density * density, held.curve)
      local wanted = { held.pose:unpack(true) }
      for index, element in { pose:unpack(true) } do
        expect.equal(element, wanted[index], `element {index}`)
      end
    end
  end
end)

return test
