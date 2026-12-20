-- Covers each handle's drag, which proposes only its own degree of freedom from a ray or a point on its track; the
-- drags of a ray from the head at a panel straight ahead, whose rings about x and y it sees edge on and whose z arrow
-- it sees end on, and of a plane it sees near the horizon; and the constraint that keeps a session on that degree of
-- freedom and declares it to assists.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local facing = require '@lunette-plugins/manipulation/facing'
local gizmo = require '@lunette-plugins/manipulation/gizmo-geometry'
local expect = testing.expect
local test = testing.suite()

local ANGLE = math.rad(6)
local HEAD = vector.create(0, 0, 0)

local function near(actual: vector, wanted: vector, context: string): ()
  expect.near(vector.magnitude(actual - wanted), 0, 1e-5, context)
end

local function handle(kind: gizmo.Kind, axis: number): gizmo.Handle
  for _, which in gizmo.HANDLES do
    if which.kind == kind and which.axis == axis then
      return which
    end
  end
  error(`no {kind} handle about {axis}`)
end

local function flat(pose: Mat4): gizmo.Target
  return { pose = pose, width = 0.8, height = 0.6, curve = 0, curveAxis = 0 }
end

local function place(target: gizmo.Target, frameAxes: boolean?): gizmo.Placement
  return gizmo.place(target, { head = HEAD, angle = ANGLE, frameAxes = frameAxes == true })
end

local function centreOf(shape: gizmo.Shape): vector
  if shape.kind == 'arrow' then
    return (shape.neck + shape.tip) / 2
  end
  return shape.centre
end

local START: interaction.TargetState = { pose = lovr.math.newMat4():translate(0, 0, -1), scale = 0.8 }

local function drag(placement: gizmo.Placement, which: gizmo.Handle, from: vector): gizmo.Drag
  local point = assert(gizmo.pointOn(placement, which, from))
  return assert(gizmo.begin(placement, which, START, point))
end

-- A drag that a ray from the head through a point starts, and the proposal that a ray through another point makes.
local function aim(
  placement: gizmo.Placement,
  which: gizmo.Handle,
  at: vector,
  start: interaction.TargetState?
): gizmo.Drag
  return assert(gizmo.aim(placement, which, start or START, HEAD, vector.normalize(at - HEAD)))
end

local function follow(dragged: gizmo.Drag, at: vector): interaction.TargetState
  return gizmo.follow(dragged, HEAD, vector.normalize(at - HEAD), 0.1)
end

-- The point of a ring at an angle from its first axis towards its second, and beyond its centre by `out`.
local function onRing(shape: gizmo.Shape, angle: number, out: number?): vector
  assert(shape.kind == 'ring', 'a ring')
  return shape.centre + (shape.u * math.cos(angle) + shape.v * math.sin(angle)) * shape.radius * (out or 1)
end

-- The point that a ray from the head through a point meets at the depth of the gizmo's centre.
local function atCentre(placement: gizmo.Placement, point: vector): vector
  return point * (placement.centre.z / point.z)
end

test('an arrow moves along its axis only, and a plane handle within its plane', function()
  local placement = place(flat(lovr.math.newMat4():translate(0, 0, -1)))
  local arrow = gizmo.shape(placement, handle('move', 1)) :: any
  local aimed = aim(placement, handle('move', 1), arrow.tip)
  local moved = assert(follow(aimed, arrow.tip + vector.create(0.1, 0, 0)).pose)
  near(facing.position(moved), vector.create(0.1, 0, -1), 'a ray along the axis moves the target with it')
  local dragged = drag(placement, handle('move', 1), arrow.tip)
  local point = assert(gizmo.pointOn(placement, handle('move', 1), arrow.tip + vector.create(0.1, 0.04, 0.03)))
  moved = assert(gizmo.propose(dragged, point, 0.1).pose)
  near(facing.position(moved), vector.create(0.1, 0, -1), 'and a point off the axis moves it along the axis alone')
  local square = gizmo.shape(placement, handle('plane', 3)) :: any
  dragged = drag(placement, handle('plane', 3), square.centre)
  point = assert(gizmo.pointOn(placement, handle('plane', 3), square.centre + vector.create(0.1, -0.05, 0.2)))
  moved = assert(gizmo.propose(dragged, point, 0.1).pose)
  near(facing.position(moved), vector.create(0.1, -0.05, -1), 'the plane handle moves within its plane')
end)

test('a ring turns about its axis through the pivot, past half a turn', function()
  local placement = place(flat(lovr.math.newMat4():translate(0, 0, -1)))
  local ring = gizmo.shape(placement, handle('turn', 3)) :: any
  local dragged = drag(placement, handle('turn', 3), ring.centre + ring.u * ring.radius)
  local turned: interaction.TargetState = {}
  for step = 1, 6 do
    local angle = step * math.pi / 4
    local point = ring.centre + (ring.u * math.cos(angle) + ring.v * math.sin(angle)) * ring.radius
    turned = gizmo.propose(dragged, assert(gizmo.pointOn(placement, handle('turn', 3), point)), 0.1)
  end
  local pose = assert(turned.pose)
  near(facing.position(pose), vector.create(0, 0, -1), 'the pivot stays')
  expect.near(
    facing.twist(assert(START.pose), pose, vector.create(0, 0, 1)),
    -math.pi / 2,
    1e-5,
    'it turned 270 degrees'
  )
  expect.near(dragged.turned, 3 * math.pi / 2, 1e-9, 'which the drag counts past half a turn')
end)

test('the scale handle scales by the ratio of its distance from the centre, to no less than the least', function()
  local placement = place(flat(lovr.math.newMat4():translate(0, 0, -1)))
  local ball = gizmo.shape(placement, handle('scale', 0)) :: any
  local dragged = drag(placement, handle('scale', 0), ball.centre)
  local further = placement.centre + (ball.centre - placement.centre) * 1.5
  local scaled = gizmo.propose(dragged, assert(gizmo.pointOn(placement, handle('scale', 0), further)), 0.1)
  expect.near(scaled.scale, 1.2, 1e-6, 'half as far again is half as wide again')
  expect.equal(scaled.pose, nil, 'and proposes no pose')
  local least = gizmo.propose(dragged, assert(gizmo.pointOn(placement, handle('scale', 0), placement.centre)), 0.1)
  expect.equal(least.scale, 0.1, 'the centre gives the least width')
  expect.equal(gizmo.begin(placement, handle('done', 0), START, placement.centre), nil, 'the done handle does not drag')
end)

test('a ray from the head turns a ring that faces it by the angle it sweeps about the centre', function()
  local placement = place(flat(assert(START.pose)))
  local ring = gizmo.shape(placement, handle('turn', 3))
  local dragged = aim(placement, handle('turn', 3), onRing(ring, math.pi / 4))
  local pose = assert(follow(dragged, onRing(ring, 3 * math.pi / 4, 0.5)).pose)
  expect.near(facing.twist(assert(START.pose), pose, vector.create(0, 0, 1)), math.pi / 2, 1e-4, 'a quarter sweep')
  near(facing.position(pose), vector.create(0, 0, -1), 'about the pivot')
  -- Turned to face away, the panel's z points away from the head, so the same sweep turns it the other way about it.
  local away: interaction.TargetState = { pose = lovr.math.newMat4():translate(0, 0, -1):rotate(math.pi, 0, 1, 0) }
  local behind = place(flat(assert(away.pose)))
  local backRing = gizmo.shape(behind, handle('turn', 3))
  local swept =
    assert(follow(aim(behind, handle('turn', 3), onRing(backRing, 0), away), onRing(backRing, -math.pi / 2)).pose)
  expect.near(
    facing.twist(assert(away.pose), swept, vector.create(0, 0, 1)),
    math.pi / 2,
    1e-4,
    'anticlockwise as seen'
  )
end)

test('a ray from the head turns a ring it sees edge on by its travel along the tangent over the radius', function()
  local placement = place(flat(assert(START.pose)))
  -- The head sees the ring about x as an upright segment and the ring about y as a level one, and each ring's tangent
  -- on its near half as running down and right.
  local cases: { { vector } } = {
    { vector.create(0, 1, 0), vector.create(0, -1, 0) },
    { vector.create(1, 0, 0), vector.create(1, 0, 0) },
  }
  for index, case in cases do
    local along, travel = case[1], case[2]
    local which = handle('turn', index)
    local ring = gizmo.shape(placement, which)
    assert(ring.kind == 'ring', 'a ring')
    -- Beyond the arrow's tip on the ring's near half, which the head sees on the segment the ring makes.
    local pressed = ring.centre + (along * 0.92 + vector.create(0, 0, 0.39)) * ring.radius
    expect.equal(gizmo.hit(placement, HEAD, vector.normalize(pressed - HEAD)), which, 'the ray meets the ring edge on')
    local from = atCentre(placement, pressed)
    local pose = assert(follow(aim(placement, which, pressed), from + travel * (ring.radius * math.pi / 4)).pose)
    local unit = placement.axes[index]
    expect.near(facing.twist(assert(START.pose), pose, unit), math.pi / 4, 1e-4, `an eighth about axis {index}`)
    near(facing.position(pose), vector.create(0, 0, -1), 'about the pivot')
  end
end)

test('a ray from the head moves the panel in depth along an arrow it sees end on', function()
  local placement = place(flat(assert(START.pose)))
  local arrow = gizmo.shape(placement, handle('move', 3))
  assert(arrow.kind == 'arrow', 'an arrow')
  expect.equal(gizmo.hit(placement, HEAD, vector.normalize(arrow.tip - HEAD)), handle('move', 3), 'the ray meets it')
  local dragged = aim(placement, handle('move', 3), arrow.tip)
  local up = assert(follow(dragged, placement.centre + vector.create(0, 0.05, 0)).pose)
  near(facing.position(up), vector.create(0, 0, -1.1), 'upward travel pushes it away at twice the travel')
  local down = assert(follow(dragged, placement.centre - vector.create(0, 0.05, 0)).pose)
  near(facing.position(down), vector.create(0, 0, -0.9), 'and downward travel pulls it nearer')
end)

test('a plane handle the head sees near the horizon keeps a ray along the horizon within reach', function()
  -- A panel a metre ahead and below the head, whose horizontal plane handle the head sees about 17 degrees from edge on.
  local below: interaction.TargetState = { pose = lovr.math.newMat4():translate(0, -0.3, -1) }
  local placement = place(flat(assert(below.pose)))
  local which = handle('plane', 2)
  expect.falsy(gizmo.muted(placement, which), 'the plane handle is not muted')
  local square = gizmo.shape(placement, which)
  assert(square.kind == 'square', 'a square')
  local dragged = aim(placement, which, square.centre, below)
  -- The ray's point lies within four times the head's distance of the centre, and the drag started on the handle.
  local reach = 4 * vector.magnitude(placement.centre - HEAD) + placement.size
  for _, toward in { vector.create(0, -0.001, -1), vector.create(0, 0, -1), vector.create(0.2, 0.4, -1) } do
    local moved = facing.position(assert(follow(dragged, toward).pose))
    expect.near(moved.y, -0.3, 1e-6, 'the panel stays in its plane')
    expect.truthy(vector.magnitude(moved - vector.create(0, -0.3, -1)) <= reach, 'within reach of the head')
    expect.truthy(moved.z < -1, 'and away from it')
  end
end)

test("each handle's constraint keeps a free proposal on its degree of freedom and declares it", function()
  local placement = place(flat(lovr.math.newMat4():translate(0, 0, -1):rotate(0.4, 0, 1, 0)))
  local free: interaction.TargetState = {
    pose = lovr.math.newMat4():translate(0.3, 0.2, -0.7):rotate(0.5, 1, 1, 0),
    scale = 1.3,
    contentSize = { width = 10, height = 10 },
    curvature = { curve = 1, axis = 0 },
  }
  local session = { start = START } :: any
  for _, which in gizmo.HANDLES do
    local shape = gizmo.shape(placement, which)
    local dragged = gizmo.begin(placement, which, START, centreOf(shape))
    if dragged then
      local constraint = gizmo.constraint(dragged)
      local kept = constraint.run(session, free)
      local declared = assert(constraint.free)
      expect.equal(kept.contentSize, nil, `a {which.kind} drag keeps no content size`)
      expect.equal(kept.curvature, nil, `nor a curvature`)
      if which.kind == 'scale' then
        expect.equal(kept.pose, nil, 'a scale drag keeps no pose')
        expect.equal(kept.scale, 1.3, 'and keeps the width')
        expect.equal(#assert(declared.translation), 0, 'it frees no translation')
      else
        expect.equal(kept.scale, nil, `a {which.kind} drag keeps no scale`)
        local pose, from = assert(kept.pose), assert(START.pose)
        local offset = facing.position(pose) - facing.position(from)
        local axis = placement.axes[which.axis]
        if which.kind == 'move' then
          near(offset, axis * vector.dot(offset, axis), 'a move stays on its axis')
          expect.equal(#assert(declared.translation), 1, 'and frees one direction')
        elseif which.kind == 'plane' then
          expect.near(vector.dot(offset, axis), 0, 1e-6, 'a plane move stays in its plane')
          expect.equal(#assert(declared.translation), 2, 'and frees two directions')
        else
          near(offset, vector.zero, 'a turn keeps the pivot')
          near(assert(declared.rotation)[1], axis, 'and frees its axis')
        end
      end
    end
  end
end)

return test
