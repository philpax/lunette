-- Covers rigid group transforms, member lifetime, and the session reservations shared by groups and members.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local fixture = require './support/sessions'

local expect = testing.expect
local test = testing.suite()

local function placed(x: number, y: number?): Mat4
  return lovr.math.newMat4():translate(x, y or 0, -2)
end

local function pair(f: fixture.Fixture): (fixture.Surface, fixture.Surface, interaction.Target, interaction.Target)
  local left, right = f:surface(), f:surface()
  left.pose = placed(-1)
  right.pose = placed(1)
  return left, right, f:target(left), f:target(right)
end

local function at(pose: Mat4, x: number, y: number): ()
  local px, py, pz = pose:getPosition()
  expect.near(px, x, 1e-6)
  expect.near(py, y, 1e-6)
  expect.near(pz, -2, 1e-6)
end

test('group motion and rotation preserve the rigid frame and do not accumulate error', function()
  local f = fixture()
  local left, right, a, b = pair(f)
  left.pose:rotate(math.pi / 4, 0, 0, 1)
  local group = assert(f.service:groupTarget { a, b })
  expect.falsy(group.supports.contentSize)
  expect.falsy(group.supports.curvature)
  local control = assert(f.service:begin(f.owner, { target = group }))
  local start = assert(control.session.start.pose)
  at(start, 0, 0)
  expect.equal((start:getOrientation()), 0, 'the axes start in the workspace frame')
  expect.raises(function(): ()
    control:propose { contentSize = { width = 300, height = 200 } }
  end, 'only pose and scale')
  expect.raises(function(): ()
    control:propose { curvature = { curve = 1, axis = 0 } }
  end, 'only pose and scale')
  control:propose { pose = placed(3) }
  at(left.pose, 2, 0)
  at(right.pose, 4, 0)
  local turned = placed(3):rotate(math.pi / 2, 0, 0, 1)
  control:propose { pose = turned }
  local once = lovr.math.newMat4(left.pose)
  for _ = 1, 16 do
    control:propose { pose = placed(-3) }
    control:propose { pose = turned }
  end
  expect.truthy(left.pose:equals(once), 'the same proposal produces the same transform')
  at(left.pose, 3, -1)
  at(right.pose, 3, 1)
  expect.near((left.pose:getOrientation()), math.pi * 3 / 4, 1e-6, 'the member turns with the frame')
  expect.truthy(control:cancel 'user')
  at(left.pose, -1, 0)
  at(right.pose, 1, 0)
  expect.near((left.pose:getOrientation()), math.pi / 4, 1e-6, 'cancellation restores the orientation')
  expect.equal(#f.drops, 0)
  f:close()
end)

-- A target adapter with a physical width limit tighter than that of its surface.
local function bounded(target: interaction.Target, low: number, high: number): interaction.Target
  return setmetatable({
    limit = function(_self: interaction.Target, proposal: interaction.TargetState): interaction.TargetState
      return { pose = proposal.pose, scale = if proposal.scale then math.clamp(proposal.scale, low, high) else nil }
    end,
  }, { __index = target }) :: any
end

test('the most restrictive member clamps every width and offset by the same factor', function()
  local f = fixture()
  local left, right, a, b = pair(f)
  right:setSize(2)
  local group = assert(f.service:groupTarget { bounded(a, 0.25, 1.5), bounded(b, 1, 5) })
  local control = assert(f.service:begin(f.owner, { target = group }))
  expect.equal(control.session.start.scale, 2)
  expect.equal(control:propose({ scale = 8 }).scale, 3, 'the narrow member caps growth')
  expect.equal(left.width, 1.5)
  expect.equal(right.width, 3)
  at(left.pose, -1.5, 0)
  at(right.pose, 1.5, 0)
  expect.equal(control:propose({ scale = 0.2 }).scale, 1, 'the wide member caps shrinkage')
  expect.equal(left.width, 0.5)
  expect.equal(right.width, 1)
  at(left.pose, -0.5, 0)
  at(right.pose, 0.5, 0)
  control:cancel 'user'
  expect.equal(left.width, 1)
  expect.equal(right.width, 2)
  at(left.pose, -1, 0)
  at(right.pose, 1, 0)
  f:close()
end)

test('members and overlapping groups share a reservation, and coalescing sessions commit first', function()
  local f = fixture()
  local left, right, a, b = pair(f)
  local c = f:target(f:surface())
  local group = assert(f.service:groupTarget { a, b })
  local overlap = assert(f.service:groupTarget { b, c })
  local single = assert(f.service:begin(f.owner, { target = b }))
  expect.equal(f.service:sessionOf(group), single.session)
  expect.equal(f.service:begin(f.other, { target = group }), nil)
  single:commit()
  local burst = assert(f.service:begin(f.owner, { target = b, coalesce = true }))
  burst:propose { pose = placed(5) }
  local active = assert(f.service:begin(f.other, { target = group }))
  expect.falsy(burst.session.live, 'the coalescing member commits first')
  at(assert(active.session.start.pose), 2, 0)
  expect.equal(f.service:sessionOf(a), active.session)
  expect.equal(f.service:sessionOf(overlap), active.session)
  expect.equal(f.service:begin(f.owner, { target = a }), nil)
  expect.equal(f.service:begin(f.owner, { target = overlap }), nil)
  active:commit()
  local groupBurst = assert(f.service:begin(f.owner, { target = group, coalesce = true }))
  groupBurst:propose { pose = placed(3) }
  local nextSingle = assert(f.service:begin(f.other, { target = a }))
  expect.falsy(groupBurst.session.live, 'the coalescing group commits first')
  at(left.pose, 0, 0)
  at(right.pose, 6, 0)
  nextSingle:commit()
  f:close()
end)

test('hidden and closed members leave, and cancellation restores the survivor only', function()
  local f = fixture()
  local left, right, a, b = pair(f)
  local ending: interaction.Ending? = nil
  local middle = f:surface()
  local group = assert(f.service:groupTarget { a, b, (f:target(middle)) })
  local control = assert(f.service:begin(f.owner, {
    target = group,
    onEnded = function(_control: interaction.SessionControl, result: interaction.Ending): ()
      ending = result
    end,
  }))
  control:propose { pose = placed(3) }
  left.dead = true
  middle.hidden = true
  f.session:update(0.016)
  expect.truthy(control.session.live, 'the last member can continue')
  expect.equal(#assert(group.members), 1)
  middle.hidden = false
  expect.equal(f.service:sessionOf(f:target(middle)), nil, 'a visible former member is no longer reserved')
  control:propose { pose = placed(7) }
  at(left.pose, 2, 0)
  at(middle.pose, 3, 0)
  at(right.pose, 8, 0)
  control:cancel 'user'
  at(right.pose, 1, 0)
  expect.equal(assert(ending).reason, 'user')
  f:close()
end)

for _, reason in { 'target', 'hidden' } do
  test(`the group cancels with the {reason} reason when its last member leaves`, function()
    local f = fixture()
    local left, right, a, b = pair(f)
    local group = assert(f.service:groupTarget { a, b })
    local ending: interaction.Ending? = nil
    local control = assert(f.service:begin(f.owner, {
      target = group,
      onEnded = function(_control: interaction.SessionControl, result: interaction.Ending): ()
        ending = result
      end,
    }))
    control:propose { pose = placed(3) }
    if reason == 'target' then
      left.dead, right.dead = true, true
    else
      left.hidden, right.hidden = true, true
    end
    f.session:update(0.016)
    expect.falsy(control.session.live)
    expect.equal(assert(ending).reason, reason)
    expect.equal(#f.drops, 0, 'cancellation publishes no drop')
    f:close()
  end)
end

test('a member that locks commits the group at its current state', function()
  local f = fixture()
  local left, right, a, b = pair(f)
  local group = assert(f.service:groupTarget { a, b })
  local ending: interaction.Ending? = nil
  local control = assert(f.service:begin(f.owner, {
    target = group,
    onEnded = function(_control: interaction.SessionControl, result: interaction.Ending): ()
      ending = result
    end,
  }))
  control:propose { pose = placed(3) }
  left.transformLocked = true
  f.session:update(0.016)
  expect.falsy(control.session.live)
  expect.equal(assert(ending).kind, 'commit')
  at(left.pose, 2, 0)
  at(right.pose, 4, 0)
  expect.equal(#f.drops, 2)
  expect.equal(f.drops[1].surface, left)
  expect.equal(f.drops[2].surface, right)
  f:close()
end)

return test
