-- Covers how sessions end without their owner: an interactor that returns within the grace period keeps its session,
-- a hidden target cancels with the hidden reason and reverts, the end of host input capture cancels the sessions that
-- the mouse or the keyboard drives, and a coalescing session commits once the interval passes without a step, which
-- runs only while its owner does not hold it open.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local fixture = require './support/sessions'
local expect = testing.expect
local test = testing.suite()

local function translation(x: number): Mat4
  return lovr.math.newMat4():translate(x, 0, -2)
end

local function x(surface: fixture.Surface): number
  return (surface.pose:getPosition())
end

local function recorder(): ({ interaction.Ending }, (interaction.SessionControl, interaction.Ending) -> ())
  local endings: { interaction.Ending } = {}
  return endings,
    function(_control: interaction.SessionControl, ending: interaction.Ending)
      endings[#endings + 1] = ending
    end
end

local function sample(): interaction.Input
  return {
    origin = vector.pack(0, 0, 0),
    direction = vector.pack(0, 0, -1),
    pose = lovr.math.newMat4(),
    buttons = {},
    grip = true,
    dt = 0.01,
  }
end

test('an interactor that returns within the grace period keeps the session, and one lost past it commits', function()
  local f = fixture()
  local surface = f:surface()
  local pointer = f:pointer()
  local endings, onEnded = recorder()
  local control =
    assert(f.service:begin(f.owner, { target = f:target(surface), interactor = pointer, onEnded = onEnded }))
  control:propose { pose = translation(1) }
  pointer:withdraw()
  f.session:update(0.2)
  pointer:update(sample(), { surface :: any })
  f.session:update(0.2)
  expect.truthy(control.session.live, 'a return within the grace period keeps the session')
  pointer:withdraw()
  f.session:update(0.2)
  expect.truthy(control.session.live, 'the grace period runs again from the new loss')
  f.session:update(0.2)
  expect.falsy(control.session.live, 'the loss outlasts the grace period')
  expect.equal(endings[1] and endings[1].kind, 'commit', 'tracking loss commits rather than cancels')
  expect.near(x(surface), 1, 1e-6, 'the target stays where it was placed')
  f:close()
end)

test('a hidden target cancels its session with the hidden reason, reverts it, and refuses a new one', function()
  local f = fixture()
  local surface = f:surface()
  local endings, onEnded = recorder()
  local control = assert(f.service:begin(f.owner, { target = f:target(surface), onEnded = onEnded }))
  control:propose { pose = translation(1) }
  surface.hidden = true
  f.session:update(0.01)
  expect.falsy(control.session.live, 'hiding ends the session at the next update')
  local ending = endings[1]
  expect.equal(ending and ending.kind == 'cancel' and ending.reason, 'hidden', 'with the hidden reason')
  expect.near(x(surface), 0, 1e-6, 'the cancellation reverts the move')
  expect.equal(f.service:begin(f.owner, { target = f:target(surface) }), nil, 'a hidden target refuses a session')
  -- A toolkit surface is dead while it is hidden, and its session still ends with the hidden reason.
  surface.hidden = false
  local toolkit = assert(f.service:begin(f.owner, { target = f:target(surface), onEnded = onEnded }))
  surface.hidden, surface.dead = true, true
  toolkit:propose { pose = translation(2) }
  ending = endings[2]
  expect.equal(ending and ending.kind == 'cancel' and ending.reason, 'hidden', 'a hidden toolkit surface')
  f:close()
end)

test('the end of host input capture cancels the sessions that the mouse or the keyboard drives', function()
  local f = fixture()
  local endings, onEnded = recorder()
  local function ended(): string?
    local ending = endings[#endings]
    return if ending and ending.kind == 'cancel' then ending.reason else nil
  end
  local mouse = assert(f.service:begin(f.owner, {
    target = f:target(f:surface()),
    interactor = f:pointer 'mouse',
    onEnded = onEnded,
  }))
  local controller = assert(f.service:begin(f.owner, { target = f:target(f:surface()), interactor = f:pointer() }))
  expect.equal(
    f.native.subscriptionCount 'onInputCaptureChanged',
    2,
    'the frame and the provider follow capture changes'
  )
  f.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  expect.truthy(mouse.session.live, 'a start ends nothing')
  f.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'stall' }
  expect.falsy(mouse.session.live, 'the end of capture ends the mouse session')
  expect.equal(ended(), 'source', 'with the source reason')
  expect.truthy(controller.session.live, 'a controller session goes on')
  local keyboard =
    assert(f.service:begin(f.owner, { target = f:target(f:surface()), keyRouting = true, onEnded = onEnded }))
  f.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'toggle' }
  expect.falsy(keyboard.session.live, 'the end of capture ends a session that holds key routing')
  expect.equal(ended(), 'source', 'with the source reason')
  controller:commit()
  f:close()
  expect.equal(f.native.subscriptionCount 'onInputCaptureChanged', 0, 'the subscription ends with the provider')
end)

test('a coalescing session commits once the interval passes without a step, or when its target is requested', function()
  local f = fixture()
  local surface = f:surface()
  local endings, onEnded = recorder()
  local control = assert(f.service:begin(f.owner, { target = f:target(surface), coalesce = true, onEnded = onEnded }))
  control:propose { pose = translation(1) }
  f.session:update(0.4)
  control:propose { pose = translation(2) }
  f.session:update(0.4)
  expect.truthy(control.session.live, 'each step extends the session')
  f.session:update(0.2)
  expect.falsy(control.session.live, 'the interval without a step commits it')
  expect.equal(endings[1] and endings[1].kind, 'commit', 'as a commit')
  expect.equal(#f.drops, 1, 'one burst drops once')
  local again = assert(f.service:begin(f.owner, { target = f:target(surface), coalesce = true, onEnded = onEnded }))
  again:propose { pose = translation(3) }
  local next = f.service:begin(f.owner, { target = f:target(surface) })
  expect.truthy(next, 'another request on the target proceeds')
  expect.equal(endings[2] and endings[2].kind, 'commit', 'after committing the coalescing session')
  expect.near(x(surface), 3, 1e-6, 'which keeps its step')
  assert(next):commit()
  f:close()
end)

test('a coalescing session that its owner holds open waits, and its interval runs from its release', function()
  local f = fixture()
  local surface = f:surface()
  local control = assert(f.service:begin(f.owner, { target = f:target(surface), coalesce = true }))
  control:propose { pose = translation(1) }
  control:holdOpen(true)
  f.session:update(0.4)
  f.session:update(0.4)
  expect.truthy(control.session.live, 'a held session outlasts the interval')
  control:holdOpen(false)
  f.session:update(0.4)
  expect.truthy(control.session.live, 'its release starts the interval afresh')
  f.session:update(0.2)
  expect.falsy(control.session.live, 'which then commits it')
  expect.equal(#f.drops, 1, 'once')
  local plain = assert(f.service:begin(f.owner, { target = f:target(surface) }))
  plain:holdOpen(true)
  f.session:update(1)
  expect.truthy(plain.session.live, 'a session that does not coalesce ignores it')
  expect.raises(function()
    plain:holdOpen((1 :: any) :: boolean)
  end, 'holdOpen takes a boolean')
  plain:commit()
  f:close()
end)

return test
