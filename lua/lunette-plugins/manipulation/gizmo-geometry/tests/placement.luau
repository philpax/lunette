-- Covers the gizmo's placement at a constant angular size in front of a flat panel and on the chord of a curved one,
-- the target's and the frame's axes, the handle that a ray or a point meets, the plane handles that the head sees edge
-- on, which are muted, and the touch reach of a small gizmo.
local testing = require '@testing'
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

-- The first handle that a ray from the head through a point meets.
local function aimed(placement: gizmo.Placement, point: vector): gizmo.Handle?
  return (gizmo.hit(placement, HEAD, vector.normalize(point - HEAD)))
end

local function centreOf(shape: gizmo.Shape): vector
  if shape.kind == 'arrow' then
    return (shape.neck + shape.tip) / 2
  end
  return shape.centre
end

test('a gizmo pivots at the centre, stands in front of a flat panel, and keeps its angular size', function()
  local placement = place(flat(lovr.math.newMat4():translate(0, 0, -1)))
  near(placement.pivot, vector.create(0, 0, -1), 'it pivots at the centre')
  expect.near(placement.size, math.tan(ANGLE), 1e-9, 'an arrow subtends the angle at one metre')
  expect.truthy(placement.centre.z > -1, 'it stands in front of the surface')
  near(placement.centre * vector.create(1, 1, 0), vector.zero, 'on the normal through the centre')
  local far = place(flat(lovr.math.newMat4():translate(0, 0, -3)))
  expect.near(far.size / 3, placement.size, 1e-9, 'three times as far, it is three times as large')
end)

test('a gizmo without a surface stands at its pivot and can omit the scale handle', function()
  local pivot = vector.pack(0, 0, -1)
  local placement = gizmo.place({ pose = lovr.math.newMat4():translate(pivot) }, {
    head = HEAD,
    angle = ANGLE,
    frameAxes = true,
    scaleHandle = false,
  })
  near(placement.pivot, pivot, 'the group pivots at its centre')
  near(placement.centre, pivot, 'the handles have no lift')
  expect.near(placement.size, math.tan(ANGLE), 1e-9, 'the angle is measured at the group centre')
  local scale = handle('scale', 0)
  local point = centreOf(gizmo.shape(placement, scale))
  expect.falsy(gizmo.visible(placement, scale), 'the scale handle does not draw')
  expect.equal(aimed(placement, point), nil, 'a ray passes through where scale would be')
  expect.equal(gizmo.touch(placement, point), nil, 'a fingertip does not press it either')
end)

test("its axes follow the target's by default and the workspace frame's with frame axes", function()
  local turned = lovr.math.newMat4():translate(0.5, 0.2, -1):rotate(0.6, 0, 1, 0):rotate(0.3, 1, 0, 0)
  local own = place(flat(turned))
  local dx, dy, dz = turned:mul(1, 0, 0, 0)
  near(own.axes[1], vector.normalize(vector.create(dx, dy, dz)), 'the first axis is the target x')
  dx, dy, dz = turned:mul(0, 0, 1, 0)
  near(own.axes[3], vector.normalize(vector.create(dx, dy, dz)), 'the third axis is its normal')
  local framed = place(flat(turned), true)
  near(framed.axes[1], vector.create(1, 0, 0), "the frame's x")
  near(framed.axes[2], vector.create(0, 1, 0), "the frame's up")
  near(framed.axes[3], vector.create(0, 0, 1), "the frame's z")
  near(framed.pivot, own.pivot, 'the pivot does not change')
end)

test("on a curved panel it stands on the chord through the panel's edges", function()
  local curve = 2
  local bent: gizmo.Target =
    { pose = lovr.math.newMat4():translate(0, 0, -1), width = 0.8, height = 0.6, curve = curve, curveAxis = 0 }
  local sagitta = (1 - math.cos(curve * 0.4)) / curve
  expect.near(gizmo.chord(0.8, 0.6, curve, 0), sagitta, 1e-9, 'the chord through the side edges')
  expect.near(
    gizmo.chord(0.8, 0.6, curve, math.pi / 2),
    (1 - math.cos(curve * 0.3)) / curve,
    1e-9,
    'or the top and bottom'
  )
  local placement = place(bent)
  local lift = placement.centre.z + 1 - sagitta
  local flatLift = place(flat(bent.pose)).centre.z + 1
  expect.truthy(lift > 0, 'in front of the chord')
  expect.near(lift, flatLift * (1 - sagitta), 1e-6, 'at the angular size measured from the chord')
  local away = place { pose = bent.pose, width = 0.8, height = 0.6, curve = -curve, curveAxis = 0 }
  expect.near(gizmo.chord(0.8, 0.6, -curve, 0), -sagitta, 1e-9, 'a panel bent away has its chord behind')
  expect.near(away.centre.z, place(flat(bent.pose)).centre.z, 1e-9, 'so the gizmo stands in front of its centre')
end)

test('a ray meets the handle it points at, and passes between handles', function()
  -- Seen from above and to the side, no handle lies edge on.
  local eye = vector.create(0.4, 0.3, 0)
  local placement =
    gizmo.place(flat(lovr.math.newMat4():translate(0, 0, -1)), { head = eye, angle = ANGLE, frameAxes = false })
  local function at(point: vector): gizmo.Handle?
    return (gizmo.hit(placement, eye, vector.normalize(point - eye)))
  end
  for _, which in gizmo.HANDLES do
    local shape = gizmo.shape(placement, which)
    local point = centreOf(shape)
    if shape.kind == 'ring' then
      point = shape.centre + (shape.u + shape.v) * (shape.radius / math.sqrt(2))
    end
    expect.equal(at(point), which, `a ray at the {which.kind} handle about {which.axis} meets it`)
  end
  local centre, size = placement.centre, placement.size
  expect.equal(at(centre + vector.create(0.6, -0.6, 0) * size), nil, 'a ray between handles misses')
  expect.equal(at(centre + vector.create(2, 0, 0) * size), nil, 'and one beyond the rings')
  local straight = place(flat(lovr.math.newMat4():translate(0, 0, -1)))
  local arrow = gizmo.shape(straight, handle('move', 3))
  expect.equal(aimed(straight, centreOf(arrow)), handle('move', 3), 'the arrow at the viewer wins over the rings')
end)

test('a point inside a handle touches it, and its distance from the track ends a touch drag', function()
  local placement = place(flat(lovr.math.newMat4():translate(0, 0, -1)))
  local arrow = gizmo.shape(placement, handle('move', 1))
  expect.equal(gizmo.touch(placement, centreOf(arrow)), handle('move', 1), 'a point on the arrow touches it')
  expect.equal(gizmo.touch(placement, placement.centre + vector.create(3, 3, 3)), nil, 'a far point touches none')
  expect.truthy(gizmo.distance(placement, placement.centre + vector.create(3, 0, 0)) > 0, 'and is apart from all')
  local off = centreOf(arrow) + vector.create(0, 0.05, 0.02)
  expect.near(gizmo.offTrack(placement, handle('move', 1), off), math.sqrt(0.0029), 1e-6, 'off the arrow by its offset')
  expect.near(gizmo.offTrack(placement, handle('plane', 3), off), 0.02, 1e-6, 'off a plane by its height')
end)

test('a plane handle the head sees edge on is muted and takes no hit or touch', function()
  local placement = place(flat(lovr.math.newMat4():translate(0, 0, -1)))
  expect.truthy(gizmo.muted(placement, handle('plane', 1)), 'the upright plane handle through the head is muted')
  expect.truthy(gizmo.muted(placement, handle('plane', 2)), 'and so is the level one')
  expect.falsy(gizmo.muted(placement, handle('plane', 3)), 'but not the one that faces the head')
  for _, which in gizmo.HANDLES do
    if which.kind ~= 'plane' then
      expect.falsy(gizmo.muted(placement, which), `nor the {which.kind} handle about {which.axis}`)
    end
  end
  local square = gizmo.shape(placement, handle('plane', 1))
  expect.truthy(aimed(placement, centreOf(square)) ~= handle('plane', 1), 'a ray at the muted handle does not meet it')
  expect.truthy(gizmo.touch(placement, centreOf(square)) ~= handle('plane', 1), 'nor does a fingertip in it')
  local unseen = gizmo.place(flat(lovr.math.newMat4():translate(0, 0, -1)), { angle = ANGLE, frameAxes = false })
  expect.falsy(gizmo.muted(unseen, handle('plane', 1)), 'without a tracked head nothing is muted')
end)

test('a fingertip touches a handle within the touch reach, however small the gizmo', function()
  -- A gizmo a fifth of a metre away, whose arrow is about two centimetres long and a few millimetres thick.
  local placement = place(flat(lovr.math.newMat4():translate(0, 0, -0.2)))
  local arrow = gizmo.shape(placement, handle('move', 1))
  assert(arrow.kind == 'arrow', 'an arrow')
  expect.truthy(arrow.reach < gizmo.TOUCH_REACH, 'the arrow reaches less than the touch reach')
  local middle = centreOf(arrow)
  local beside = middle + vector.create(0, 0, gizmo.TOUCH_REACH * 0.9)
  expect.equal(gizmo.touch(placement, beside), handle('move', 1), 'a fingertip within the touch reach touches it')
  local far = middle + vector.create(0, 0, gizmo.TOUCH_REACH * 1.5)
  expect.truthy(gizmo.touch(placement, far) ~= handle('move', 1), 'and one beyond it does not')
end)

return test
