-- Covers one-handed grabs: their start by grip or by a trigger on a surface that asks for it, rigid follow, the depth
-- axis, the redirect to an owning surface, lock refusal, and the commit on release.
local testing = require '@testing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

test('a grip carries the surface rigidly with the hand, and its release commits one drop', function()
  local f = fixture()
  local pointer = f:pointer()
  local plate = f:surface('plate', -1)
  local initial = lovr.math.newMat4(plate.pose)
  f:update(pointer, { plate }, { grip = true })
  expect.equal(pointer.session and pointer.session.target.surface, plate, 'the grip grabs')
  local moved = lovr.math.newMat4():translate(0.2, 0.1, 0):rotate(0.8, 0, 1, 0)
  f:update(pointer, { plate }, { grip = true, pose = moved })
  local expected = lovr.math.newMat4(moved):mul(initial)
  for _, point in { { 0, 0, 0, 1 }, { 1, 0, 0, 0 }, { 0, 0, 1, 0 } } do
    local x, y, z = plate.pose:mul(table.unpack(point))
    local ex, ey, ez = expected:mul(table.unpack(point))
    expect.near(x, ex, 1e-5, 'the surface follows the hand in x')
    expect.near(y, ey, 1e-5, 'the surface follows the hand in y')
    expect.near(z, ez, 1e-5, 'the surface follows the hand in z')
  end
  expect.equal(#f.drops, 0, 'nothing drops while held')
  f:update(pointer, { plate }, { pose = moved })
  expect.equal(pointer.session, nil, 'releasing the grip ends the grab')
  expect.equal(#f.drops, 1, 'exactly one drop')
  expect.equal(f.drops[1].surface, plate, 'the dropped surface')
  f:close()
end)

test('in a turned workspace frame the surface still follows the tracked hand rigidly in runtime space', function()
  local frame = lovr.math.newMat4():translate(2, 0, 0):rotate(math.pi / 2, 0, 1, 0):rotate(0.4, 1, 0, 0)
  local f = fixture(frame)
  local pointer = f:pointer()
  local plate = f:surface('plate', -1)
  local initial = lovr.math.newMat4(plate.pose)
  f:update(pointer, { plate }, { grip = true })
  expect.equal(pointer.session and pointer.session.target.surface, plate, 'the grip grabs')
  local moved = lovr.math.newMat4():translate(0.2, 0.1, 0):rotate(0.8, 0, 1, 0)
  f:update(pointer, { plate }, { grip = true, pose = moved })
  -- The hand moved by `moved` from the identity in runtime space, so the surface's runtime pose moved by it too.
  local expected = lovr.math.newMat4(frame):invert():mul(moved):mul(frame):mul(initial)
  for index, value in { plate.pose:unpack(true) } do
    expect.near(value, ({ expected:unpack(true) })[index], 1e-5, `component {index} of the frame-relative pose`)
  end
  f:close()
end)

test(
  'the hand stays within the dead zone without moving the surface, and the depth axis pushes it along the ray',
  function()
    local f = fixture()
    local pointer = f:pointer()
    local plate = f:surface 'plate'
    f:update(pointer, { plate }, { grip = true })
    f:update(pointer, { plate }, { grip = true, x = 0.001 })
    expect.equal(plate.moves, 0, 'a hand within the dead zone leaves the surface')
    f:update(pointer, { plate }, { grip = true, scrollY = 1, dt = 1 })
    local _, _, z = plate.pose:getPosition()
    expect.near(z, -3.2, 1e-5, 'the depth axis pushes the surface away at the reach scale')
    for _ = 1, 5 do
      f:update(pointer, { plate }, { grip = true, scrollY = 1, dt = 1 })
    end
    _, _, z = plate.pose:getPosition()
    expect.near(z, -6, 1e-5, 'the reach maximum stops the push')
    f:update(pointer, { plate }, { grip = true, scrollY = 0.1, dt = 1 })
    _, _, z = plate.pose:getPosition()
    expect.near(z, -6, 1e-5, 'a deflection within the dead zone does not push')
    f:update(pointer, { plate }, {})
    f:close()
  end
)

test('a grip cancels a gesture before the surface moves and cannot reactivate its held trigger', function()
  local f = fixture()
  local pointer = f:pointer()
  local target = f:surface 'movable'
  local setPose = target.setPose
  function target:setPose(pose: Mat4)
    expect.equal(#f:matching('cancel', pointer, target), 1, 'the capture cancels before the first motion')
    setPose(self, pose)
  end
  f:update(pointer, { target }, { buttons = { left = true } })
  f:update(pointer, { target }, { grip = true, buttons = { left = true } })
  expect.equal(f:matching('cancel', pointer, target)[1].reason, 'session', 'the session cancels the gesture')
  expect.truthy(pointer.session, 'the grip grabs')
  f:update(pointer, { target }, { grip = true, buttons = { left = true }, x = 0.2 })
  expect.truthy(target.moves > 0, 'a held grip moves the surface')
  f:update(pointer, { target }, { buttons = { left = true } })
  expect.equal(#f:matching('press', pointer, target), 1, 'the end of a grab cannot restart its held trigger')
  expect.equal(#f:matching('release', pointer, target), 0, 'a cancelled gesture is not released')
  f:close()
end)

test('a trigger on a titlebar grabs the surface it names, and a lock or a withdrawn target refuses it', function()
  local f = fixture()
  local pointer = f:pointer()
  local panel = f:surface 'panel'
  panel.grabbable = false
  local titlebar = f:surface('titlebar', -1.9)
  titlebar.grabbable = false
  function titlebar:triggerGrabs(): boolean
    return true
  end
  function titlebar:grabTarget(): fixture.Surface
    return panel
  end
  f:update(pointer, { titlebar, panel }, { grip = true })
  expect.equal(pointer.session, nil, 'a surface that is not grabbable refuses a grip')
  f:update(pointer, { titlebar, panel })
  f:update(pointer, { titlebar }, { buttons = { left = true } })
  expect.equal(pointer.session, nil, 'a target that is not offered refuses the grab')
  f:update(pointer, { titlebar }, {})
  titlebar.transformLocked = true
  f:update(pointer, { titlebar, panel }, { buttons = { left = true } })
  expect.equal(pointer.session, nil, 'a locked titlebar refuses the grab')
  f:update(pointer, { titlebar, panel }, {})
  titlebar.transformLocked = false
  panel.transformLocked = true
  f:update(pointer, { titlebar, panel }, { buttons = { left = true } })
  expect.equal(pointer.session, nil, 'a locked target refuses the grab')
  f:update(pointer, { titlebar, panel }, {})
  panel.transformLocked = false
  local presses = #f:matching('press', pointer)
  expect.equal(presses, 3, 'each refused grab presses the titlebar instead')
  f:update(pointer, { titlebar, panel }, { buttons = { left = true } })
  expect.equal(pointer.session and pointer.session.target.surface, panel, 'the trigger grabs the named surface')
  expect.equal(#f:matching('press', pointer), presses, 'the grabbing press reaches no surface')
  f:update(pointer, { titlebar }, { buttons = { left = true }, x = 0.3 })
  expect.equal(pointer.session, nil, 'a target that is no longer offered ends the grab')
  expect.equal(#f.drops, 1, 'and commits it')
  f:close()
end)

test('trigger grab queries receive the current finite hit and cannot continue after teardown', function()
  for _, destroyPointer in { false, true } do
    local f = fixture()
    local pointer = f:pointer()
    local target = f:surface 'query'
    local queries = 0
    target.triggerGrabs = function(_self: fixture.Surface, x: number, y: number): boolean
      queries += 1
      expect.near(x, 0.7, 1e-6, 'the current hit x reaches the query')
      expect.near(y, 0.5, 1e-6, 'the current hit y reaches the query')
      if destroyPointer then
        pointer:destroy()
      else
        target.dead = true
      end
      return true
    end
    f:update(pointer, { target }, { x = 0.2, buttons = { left = true } })
    expect.equal(queries, 1, 'one query on the primary edge')
    expect.equal(pointer.session, nil, 'a dead query participant cannot start a grab')
    expect.equal(#f:matching 'press', 0, 'teardown cannot fall through to press delivery')
    f:close()
  end
end)

test('an invalid trigger grab answer is reported, and the press still reaches the surface', function()
  local f = fixture()
  local pointer = f:pointer()
  local target = f:surface 'invalid-query'
  target.triggerGrabs = function(): any
    return 'yes'
  end
  f:update(pointer, { target }, { buttons = { left = true } })
  local reports = f:reports()
  expect.equal(#reports, 1, 'the observer failure is reported')
  expect.truthy(reports[1]:find('triggerGrabs answers a boolean', 1, true), 'the report identifies the query')
  expect.equal(pointer.session, nil, 'nothing is grabbed')
  expect.equal(#f:matching('press', pointer, target), 1, 'the press is not lost')
  f:close()
end)

return test
