-- Covers a second interactor joining a grab: uniform scale by the hands' separation, the resize minimum, a partner
-- letting go or losing tracking, and the refusal of an interactor of another kind.
local testing = require '@testing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local function at(x: number): Mat4
  return lovr.math.newMat4():translate(x, 0, 0)
end

test('two pointers share a grab: pushing, dragging, scaling, and a partner letting go', function()
  local f = fixture()
  local first, second = f:pointer(), f:pointer()
  local target = f:surface 'shared'
  f:update(first, { target }, { grip = true })
  f:update(first, { target }, { grip = true, pose = at(1), scrollY = 1, dt = 1 })
  local x, _, z = target.pose:getPosition()
  expect.near(x, 1, 1e-5, 'the drag moves the surface with the hand')
  expect.truthy(z < -2, 'the push moves the surface along the ray')
  f:update(first, { target }, { grip = true, pose = at(0) })
  f:update(second, { target }, { grip = true, pose = at(1) })
  expect.equal(second.session, first.session, 'the second hand joins the session')
  f:update(second, { target }, { grip = true, pose = at(2) })
  expect.near(target.width, 2, 1e-5, 'two hands moving apart scale the surface')
  expect.near(target.height, 2, 1e-5, 'uniformly')
  f:update(first, { target }, { pose = at(0) })
  expect.equal(first.session, nil, 'the first hand lets go')
  expect.truthy(second.session, 'the grab continues with the other hand')
  expect.equal(#f.drops, 0, 'one hand letting go drops nothing')
  f:update(second, { target }, { grip = true, pose = at(2) })
  f:update(second, { target }, { grip = true, pose = at(5) })
  expect.near((target.pose:getPosition()), 3, 1e-5, 'the remaining hand carries the surface from where it was')
  f:update(second, { target }, { pose = at(5) })
  expect.equal(#f.drops, 1, 'a two-handed grab drops once')
  f:close()
end)

test('the resize minimum bounds a two-handed scale, and a partner losing tracking rebases without a jump', function()
  local f = fixture()
  local first, second = f:pointer(), f:pointer()
  local target = f:surface 'shared'
  f:update(first, { target }, { grip = true })
  f:update(second, { target }, { grip = true, pose = at(1) })
  local poses = 0
  f.service:addStage(f.owner, {
    kind = 'assist',
    run = function(_session: any, state: any): any
      if state.pose then
        poses += 1
      end
      return state
    end,
  })
  f:update(second, { target }, { grip = true, pose = at(0.05) })
  expect.near(target.width, 0.15, 1e-5, 'the resize minimum bounds the width')
  expect.equal(poses, 0, 'a two-handed scale proposes no pose')
  first:withdraw()
  expect.truthy(first.session, 'the lost hand stays within the grace period')
  f:tick(0.5)
  expect.equal(first.session, nil, 'and leaves the session after it')
  expect.truthy(second.session, 'the other hand keeps it')
  local before = lovr.math.newMat4(target.pose)
  f:update(second, { target }, { grip = true, pose = at(0.05) })
  expect.near((target.pose:getPosition()), (before:getPosition()), 1e-6, 'the rebase does not move the surface')
  f:update(second, { target }, { grip = true, pose = at(1.05) })
  expect.near((target.pose:getPosition()), (before:getPosition()) + 1, 1e-5, 'the remaining hand carries the surface')
  second:withdraw()
  f:tick(0.5)
  expect.equal(second.session, nil, 'tracking loss of the last hand past the grace period ends the grab')
  expect.equal(#f.drops, 1, 'and commits it')
  f:close()
end)

test('a mouse cannot join a controller grab', function()
  local f = fixture()
  local controller, mouse = f:pointer(), f:pointer 'mouse'
  local target = f:surface 'shared'
  f:update(controller, { target }, { grip = true })
  f:update(mouse, { target }, { grip = true, pose = at(1) })
  expect.equal(mouse.session, nil, 'the mouse stays out of the session')
  expect.equal(#assert(controller.session).interactors, 1, 'the session keeps one interactor')
  expect.equal(target.width, 1, 'nothing scales')
  f:close()
end)

return test
