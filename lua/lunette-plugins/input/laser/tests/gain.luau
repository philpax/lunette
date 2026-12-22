-- Covers the laser's gain pipeline: a press right after a fast re-aim, the precision modifier on the ray that picks and
-- draws and its fraction of full gain for slow motion, the direct pose that a grab within reach follows, the offset
-- that eases away after a session, the offset and grip that a brief tracking loss keeps during a session, the stages
-- hook, the check of the input ray, and the migration of saved aim settings.
local testing = require '@testing'
local expect = testing.expect
local laserContract = require '@lunette-contracts/laser'
local interactionContract = require '@lunette-contracts/interaction'
local gain = require '@lunette-plugins/manipulation/gain'
local laser = require '../'
local config = require '../config'
local vrUi = require '@testing/vr-ui'

local test = testing.suite()

type Env = {
  native: testing.Native,
  controls: vrUi.Fixture,
  session: testing.Session,
  service: laserContract.Service,
  -- The provider's records, whose `input` is the frame that each laser last delivered.
  right: any,
}

local function start(definition: testing.Definition<laser.Config>?): Env
  local native = testing.native()
  local controls = vrUi.hands(native)
  local session = testing.start {
    'theme',
    'drops',
    'focus',
    'interaction',
    { id = 'laser', definition = definition or laser.definition },
  }
  local observed = session:observe(laserContract.capability)
  local service = assert(observed.service)
  local lasers = service:attach(assert(observed.context))
  return { native = native, controls = controls, session = session, service = service, right = lasers[2] }
end

-- Turns the right controller `yaw` radians to the right of straight ahead.
local function aim(env: Env, yaw: number): ()
  env.controls:pose('right', lovr.math.newMat4():translate(0, 1.5, 0):rotate(-yaw, 0, 1, 0))
end

local function yawOf(direction: vector): number
  return math.atan2(direction.x, -direction.z)
end

local function poseYaw(pose: Mat4): number
  local x, y, z = pose:mul(0, 0, -1, 0)
  return yawOf(vector.create(x, y, z))
end

-- Begins a session that the right pointer drives, during which speed-based gain applies.
local function drive(env: Env): interactionContract.SessionControl
  local interactions = env.session:observe(interactionContract.capability)
  local plate = { dead = false, pose = lovr.math.newMat4(), setPose = function() end }
  local service = assert(interactions.service)
  return assert(service:begin(assert(interactions.context), {
    target = assert(service:targetFor(plate :: any)),
    interactor = env.right.pointer,
  }))
end

local function update(env: Env, surfaces: { any }, frames: number?): ()
  for _ = 1, frames or 1 do
    env.service:update(surfaces)
  end
end

test('a press right after a fast re-aim lands on the control that the ray turned to', function()
  local env = start()
  local presses: { string } = {}
  -- Each control spans a hundredth of a radian, narrower than the lag of a filter that follows a jump over frames.
  local function control(name: string, yaw: number): any
    return {
      dead = false,
      grabbable = false,
      raycast = function(_: any, _origin: vector, direction: vector): (number?, number?, number?)
        if math.abs(yawOf(direction) - yaw) < 0.01 then
          return 0.5, 0.5, 2
        end
        return nil
      end,
      onPointer = function(_: any, event: laserContract.PointerEvent): ()
        if event.kind == 'press' then
          presses[#presses + 1] = name
        end
      end,
    }
  end
  local surfaces = { control('first', -0.3), control('second', 0.3) }
  aim(env, -0.3)
  update(env, surfaces, 30)
  -- The re-aim shows for one frame before the press, as a user sees the ray reach the control before pulling.
  aim(env, 0.3)
  update(env, surfaces)
  env.controls:button('right', 'trigger', true)
  update(env, surfaces)
  env.controls:button('right', 'trigger', false)
  update(env, surfaces)
  expect.equal(table.concat(presses, ' '), 'second', 'the press lands on the control the ray turned to')
  env.session:close()
end)

test("holding either hand's lower face button slows the ray to a quarter, and the ray draws as it picks", function()
  local env = start()
  local picked: vector? = nil
  local probe = {
    dead = false,
    raycast = function(_: any, origin: vector, direction: vector): nil
      if origin.x > -1 then
        picked = direction
      end
      return nil
    end,
  }
  aim(env, 0)
  update(env, { probe }, 10)
  env.controls:button('left', 'x', true)
  -- A turn of 1.25 radians per second is fast, so the speed-based gain is full and the modifier alone slows it.
  for frame = 1, 10 do
    aim(env, 0.02 * frame)
    update(env, { probe })
  end
  local delivered = env.right.input
  expect.near(yawOf(delivered.direction), 0.2 * 0.25, 0.005, 'the ray turns a quarter as far as the controller')
  expect.near(
    vector.magnitude(assert(picked) - delivered.direction),
    0,
    1e-6,
    'the delivered ray is the ray that picks'
  )

  table.clear(env.native.events.draw)
  env.service:draw(env.native.events.pass)
  local drawn: vector? = nil
  for _, call in env.native.events.draw do
    if call[1] == 'line' and math.abs((call[2] :: number) - delivered.origin.x) < 1e-6 then
      local from = vector.create(call[2] :: number, call[3] :: number, call[4] :: number)
      local to = vector.create(call[5] :: number, call[6] :: number, call[7] :: number)
      drawn = vector.normalize(to - from)
    end
  end
  expect.near(vector.magnitude(assert(drawn) - delivered.direction), 0, 1e-5, 'the drawn ray is the effective ray')

  env.controls:button('left', 'x', false)
  update(env, { probe })
  local held = yawOf(env.right.input.direction)
  for frame = 11, 13 do
    aim(env, 0.02 * frame)
    update(env, { probe })
  end
  expect.truthy(yawOf(env.right.input.direction) - held > 0.05, 'releasing the modifier restores the gain')
  env.session:close()
end)

test('during a session the direct pose applies only the modifier, and after it the offset eases away', function()
  local env = start()
  local interactions = env.session:observe(interactionContract.capability)
  local service = assert(interactions.service)
  local plate = {
    dead = false,
    pose = lovr.math.newMat4():translate(0, 1.5, -2),
    setPose = function(self: any, pose: Mat4): ()
      self.pose:set(pose)
    end,
  }
  aim(env, 0)
  update(env, {}, 10)
  env.controls:button('right', 'a', true)
  for frame = 1, 5 do
    aim(env, 0.02 * frame)
    update(env, {})
  end
  expect.near(poseYaw(env.right.input.directPose), 0.1, 1e-5, 'outside a session the direct pose is the controller')
  local control = assert(service:begin(assert(interactions.context), {
    target = assert(service:targetFor(plate :: any)),
    interactor = env.right.pointer,
  }))
  for frame = 6, 15 do
    aim(env, 0.02 * frame)
    update(env, {})
  end
  expect.near(poseYaw(env.right.input.directPose), 0.1 + 0.2 * 0.25, 1e-4, 'the direct pose turns at the fraction')
  expect.near(poseYaw(env.right.input.pose), yawOf(env.right.input.direction), 1e-5, 'the pose follows the ray')
  env.controls:button('right', 'a', false)
  update(env, {})
  expect.truthy(0.3 - yawOf(env.right.input.direction) > 0.1, 'the offset stays while the session lasts')
  control:commit()
  update(env, {})
  expect.near(poseYaw(env.right.input.directPose), 0.3, 1e-5, 'after the session the direct pose is the controller')
  update(env, {}, 20)
  expect.near(yawOf(env.right.input.direction), 0.3, 1e-3, 'and the ray eases back to it')
  env.session:close()
end)

test('tracking that returns within the grace period keeps a session its gain offset and its held grip', function()
  local env = start()
  local interactions = env.session:observe(interactionContract.capability)
  local service = assert(interactions.service)
  local plate = {
    dead = false,
    pose = lovr.math.newMat4():translate(0, 1.5, -2),
    setPose = function(self: any, pose: Mat4): ()
      self.pose:set(pose)
    end,
  }
  aim(env, 0)
  update(env, {}, 10)
  local grips: { boolean } = {}
  local control = assert(service:begin(assert(interactions.context), {
    target = assert(service:targetFor(plate :: any)),
    interactor = env.right.pointer,
    onInput = function(_control: any, _pointer: any, input: laserContract.Input): ()
      grips[#grips + 1] = input.grip == true
    end,
  }))
  env.controls:button('right', 'grip', true)
  env.controls:button('right', 'a', true)
  for frame = 1, 10 do
    aim(env, 0.02 * frame)
    update(env, {})
  end
  env.controls:button('right', 'a', false)
  update(env, {}, 10)
  local before = yawOf(env.right.input.direction)
  expect.truthy(0.2 - before > 0.1, 'the precision modifier built up an offset')
  env.controls:tracked('right', false)
  update(env, {})
  expect.truthy(control.session.live, 'the session waits out the grace period')
  env.controls:tracked('right', true)
  update(env, {})
  -- The filter starts again at the returned pose, so only its last lag separates the two.
  expect.near(yawOf(env.right.input.direction), before, 1e-3, 'the ray keeps its offset, so the target does not jump')
  expect.equal(grips[#grips], true, 'and the held grip still drives the session')
  control:commit()
  update(env, {}, 20)
  expect.near(yawOf(env.right.input.direction), 0.2, 1e-3, 'after the session the offset eases away')
  env.controls:tracked('right', false)
  update(env, {})
  env.controls:tracked('right', true)
  update(env, {})
  expect.equal(env.right.pointer.session, nil, 'a grip held across tracking loss without a session starts nothing')
  env.session:close()
end)

test('the stages hook replaces a stage, and a stage that answers a negative gain stops the update', function()
  local prism = laser.define {
    name = 'prism-laser',
    stages = function(hand: laserContract.Hand, base: laser.StagesBase): laser.Stages
      return {
        gain = gain.prism {
          minimumSpeed = 0.01,
          scalingSpeed = 0.2,
          recoverySpeed = 0.5,
          minimumTurn = 0.05,
          scalingTurn = 0.5,
          recoveryTurn = 1,
          convergence = 1,
        },
        precision = base(hand).precision,
      }
    end,
  }
  local env = start(prism)
  aim(env, 0)
  update(env, {}, 3)
  local control = drive(env)
  -- A turn of under two hundredths of a radian per second is below the minimum rate.
  for frame = 1, 30 do
    aim(env, 0.0003 * frame)
    update(env, {})
  end
  expect.near(yawOf(env.right.input.direction), 0, 1e-5, 'a turn below the minimum rate holds the ray still')
  control:commit()
  env.session:close()

  local broken = laser.define {
    name = 'broken-laser',
    stages = function(): laser.Stages
      return {
        gain = function(scale: gain.Scale): gain.Scale
          return {
            positionGain = -1,
            rotationGain = scale.rotationGain,
            positionConvergence = 0,
            rotationConvergence = 0,
          }
        end,
      }
    end,
  }
  local failing = start(broken)
  drive(failing)
  expect.raises(function()
    failing.service:update {}
  end, 'a gain stage answers a positionGain')
  failing.session:close()

  local misshapen = laser.define {
    name = 'misshapen-laser',
    stages = function(): laser.Stages
      return { precision = 0.25 :: any }
    end,
  }
  local native = testing.native()
  vrUi.hands(native)
  local session = testing.start {
    'theme',
    'drops',
    'focus',
    'interaction',
    { id = 'laser', definition = misshapen },
  }
  local observed = session:observe(laserContract.capability)
  expect.raises(function()
    assert(observed.service):attach(assert(observed.context))
  end, 'the precision stage is a function')
  session:close()
end)

test('with the modifier held a slow turn moves the ray at the fraction of full gain, not below it', function()
  local unfiltered = laser.define {
    name = 'unfiltered-laser',
    stages = function(hand: laserContract.Hand, base: laser.StagesBase): laser.Stages
      local stages = base(hand)
      return { gain = stages.gain, precision = stages.precision }
    end,
  }
  local env = start(unfiltered)
  aim(env, 0)
  update(env, {}, 3)
  env.controls:button('left', 'x', true)
  -- A turn of under two hundredths of a radian per second is below the slow turn rate, where speed-based gain alone
  -- answers its minimum.
  for frame = 1, 30 do
    aim(env, 0.0003 * frame)
    update(env, {})
  end
  expect.near(yawOf(env.right.input.direction), 0.009 * 0.25, 1e-5, 'the ray turns a quarter as far as the controller')
  env.session:close()
end)

test('a ray with a component that is not finite stops the update with the schema report', function()
  local unbounded = laser.define {
    name = 'unbounded-laser',
    readInput = function(hand: laserContract.Hand, base: laser.ReadBase): laserContract.Input?
      local frame = base(hand)
      if not frame or hand ~= 'right' then
        return frame
      end
      local broken = table.clone(frame) :: any
      broken.origin = vector.create(0, math.huge, 0)
      return broken
    end,
  }
  local env = start(unbounded)
  aim(env, 0)
  expect.raises(function()
    env.service:update {}
  end, 'laser input')
  env.session:close()
end)

test('saved aim settings migrate to the filter and the reset gap', function()
  local migrated = config.migrateSaved {
    aim = { enabled = false, minCutoff = 1, angularBeta = 3, resetAfter = 0.3 },
    fadeOut = 0.2,
  } :: any
  expect.equal(migrated.aim, nil, 'the aim field is gone')
  expect.equal(migrated.filter.enabled, false, 'the filter keeps whether it is enabled')
  expect.equal(migrated.filter.minCutoff, 1, 'and its cutoff')
  expect.equal(migrated.filter.rotationBeta, 3, 'the angular beta becomes the rotation beta')
  expect.equal(migrated.resetAfter, 0.3, 'the gap moves to the top level')
  expect.equal(migrated.fadeOut, 0.2, 'other fields stay')
  expect.equal(config.migrateSaved { fadeOut = 0.2 }, nil, 'settings without aim need no migration')
  expect.equal(config.migrateSaved { aim = 'wrong' }, nil, 'an aim that is not a table stays as it was')
  local parsed = config.schema.parse(migrated)
  expect.equal(parsed.filter.rotationBeta, 3, 'the migrated fields fit the schema')
end)

return test
