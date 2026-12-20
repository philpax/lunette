-- Covers session start and refusal, the owner's control and everyone else's view, live application, the commit and its
-- drop, cancellation with its revert, owner end, and interactor loss.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local fixture = require './support/sessions'
local expect = testing.expect
local test = testing.suite()

local function translation(x: number, y: number?, z: number?): Mat4
  return lovr.math.newMat4():translate(x, y or 0, z or -2)
end

local function x(surface: fixture.Surface): number
  return (surface.pose:getPosition())
end

local function frame(buttons: { [string]: boolean }?): interaction.Input
  return {
    origin = vector.pack(0, 0, 0),
    direction = vector.pack(0, 0, -1),
    pose = lovr.math.newMat4(),
    buttons = buttons or {},
    grip = false,
    dt = 0.016,
  }
end

test('a commit applies proposals at once and publishes one drop while the session is still visible', function()
  local f = fixture()
  local surface = f:surface()
  local target = f:target(surface)
  expect.equal(f.service:targetFor(surface :: any), target, 'a held target is answered again')
  local endings: { interaction.Ending } = {}
  local control = assert(f.service:begin(f.owner, {
    target = target,
    onEnded = function(_ended: interaction.SessionControl, ending: interaction.Ending)
      endings[#endings + 1] = ending
    end,
  }))
  local view = control.session
  expect.equal(f.service:sessionOf(target), view, 'every plugin sees the same view')
  expect.equal((view :: any).commit, nil, 'the view cannot commit')
  expect.equal((view :: any).propose, nil, 'or propose')
  expect.raises(function()
    (view :: any).live = false
  end, 'read%-only', 'the view cannot be written')
  local applied = control:propose { pose = translation(1), scale = 1 }
  expect.near(x(surface), 1, 1e-6, 'the target moves at once')
  expect.near((assert(applied.pose):getPosition()), 1, 1e-6, 'the proposal answers the state the target took')
  assert(applied.pose):translate(5, 0, 0)
  expect.near(x(surface), 1, 1e-6, 'the answered state is a copy')
  local seen: interaction.Session? = nil
  local listener = f.session:observe(require('@lunette-contracts/drops').capability)
  assert(listener.service):onDropped(assert(listener.context), {
    run = function()
      seen = f.service:sessionOf(target)
    end,
  })
  expect.truthy(control:commit(), 'the commit')
  expect.equal(seen, view, 'a drop listener still sees the session')
  expect.equal(#f.drops, 1, 'one drop')
  expect.equal(f.drops[1].surface, surface, 'the drop names the surface')
  expect.falsy(view.live, 'the session ended')
  expect.equal(f.service:sessionOf(target), nil, 'the target is free')
  expect.falsy(control:commit(), 'a second commit does nothing')
  expect.falsy(control:cancel 'user', 'a cancel after the commit does nothing')
  local ending = endings[1]
  expect.equal(#endings, 1, 'the mechanism hears the end once')
  expect.equal(ending.kind, 'commit', 'a commit')
  if ending.kind == 'commit' then
    expect.equal(table.concat(ending.changed, ' '), 'pose', 'a proposed scale that stayed the same did not change')
    expect.near((assert(ending.before.pose):getPosition()), 0, 1e-6, 'the pose before')
    expect.near((assert(ending.after.pose):getPosition()), 1, 1e-6, 'the pose after')
    expect.equal(ending.after.scale, nil, 'an unchanged component is left out')
  end
  f:close()
end)

test('a busy, dead, or locked target refuses a session, and a session takes pointers of one kind', function()
  local f = fixture()
  local surface = f:surface()
  local target = f:target(surface)
  local first = f:pointer()
  local control = assert(f.service:begin(f.owner, { target = target, interactor = first }))
  expect.equal(first.session, control.session, 'the first interactor is bound to the view')
  expect.equal(control.session.kind, 'controller', 'the session takes its first interactor kind')
  expect.equal(f.service:begin(f.other, { target = target }), nil, 'a busy target')
  local adapter: interaction.Target = {
    dead = false,
    hidden = false,
    transformLocked = false,
    surface = surface :: any,
    supports = { pose = true },
    state = function(): interaction.TargetState
      return { pose = lovr.math.newMat4(surface.pose) }
    end,
    limit = function(_self: interaction.Target, state: interaction.TargetState): interaction.TargetState
      return state
    end,
    apply = function() end,
  }
  expect.equal(f.service:begin(f.other, { target = adapter }), nil, 'another target for the same surface')
  expect.equal(f.service:sessionOf(adapter), control.session, 'which answers the same session')
  local mouse = f:pointer 'mouse'
  expect.falsy(control:attach(mouse), "another kind's attach")
  expect.equal(mouse.session, nil, 'the refused pointer stays free')
  local second = f:pointer()
  expect.truthy(control:attach(second), 'a second controller joins')
  expect.equal(#control.session.interactors, 2, 'two interactors')
  expect.falsy(control:attach(second), 'a bound pointer does not attach twice')
  local elsewhere = f:surface(-3)
  expect.equal(
    f.service:begin(f.owner, { target = f:target(elsewhere), interactor = first }),
    nil,
    'a pointer in a session cannot start another'
  )
  expect.equal(f.service:sessionOf(f:target(elsewhere)), nil, 'the refused start leaves no session')
  control:cancel 'user'
  expect.equal(first.session, nil, 'the end unbinds the first interactor')
  expect.equal(second.session, nil, 'the end unbinds the second interactor')

  local locked = f:surface()
  locked.transformLocked = true
  expect.equal(f.service:begin(f.owner, { target = f:target(locked) }), nil, 'a transform-locked target')
  local dying = f:surface()
  local dyingTarget = f:target(dying)
  dying.dead = true
  expect.equal(f.service:begin(f.owner, { target = dyingTarget }), nil, 'a dead target')
  expect.equal(f.service:targetFor(dying :: any), nil, 'a dead surface has no target')
  expect.raises(function()
    control:cancel('bored' :: any)
  end, 'declared reasons', 'an undeclared reason')
  expect.raises(function()
    f.service:begin(f.owner, { target = { dead = false } :: any })
  end, 'state function', 'a target without its methods')
  local other = assert(f.service:begin(f.owner, { target = f:target(f:surface()) }))
  expect.raises(function()
    other:propose { pose = 5 :: any }
  end, 'pose is a Mat4', 'a proposal with a wrong component')
  expect.raises(function()
    other:propose(({ position = translation(1) } :: any) :: interaction.TargetState)
  end, 'unknown field position', 'a proposal with an unknown component')
  f:close()
end)

test('a cancellation restores only what the session changed, and its owner hears the reason', function()
  local f = fixture()
  local surface = f:surface()
  local reasons: { string } = {}
  local function heard(_ended: interaction.SessionControl, ending: interaction.Ending)
    if ending.kind == 'cancel' then
      reasons[#reasons + 1] = ending.reason
    end
  end
  local control = assert(f.service:begin(f.owner, { target = f:target(surface), onEnded = heard }))
  assert(control.session.start.pose):translate(9, 0, 0)
  control:propose { scale = 2 }
  expect.equal(surface.width, 2, 'the scale applies')
  surface:setPose(translation(5))
  expect.truthy(control:cancel 'user', 'the cancel')
  expect.equal(surface.width, 1, 'the changed scale reverts')
  expect.near(x(surface), 5, 1e-6, "another writer's pose stays")

  local moved = f:surface()
  control = assert(f.service:begin(f.owner, { target = f:target(moved), onEnded = heard }))
  assert(control.session.start.pose):translate(9, 0, 0)
  control:propose { pose = translation(3) }
  control:cancel 'user'
  expect.near(x(moved), 0, 1e-6, "a reader's change to the start does not change the revert")
  expect.equal(#f.drops, 0, 'a cancellation publishes no drop')

  local dying = f:surface()
  control = assert(f.service:begin(f.owner, { target = f:target(dying), onEnded = heard }))
  dying.dead = true
  local view = control.session
  expect.truthy(view.live, 'nothing has noticed the death yet')
  expect.equal(f.service:sessionOf(view.target), nil, 'reading the session of a dead target ends it')
  expect.falsy(view.live, 'with the target reason')

  local unloaded = f:surface()
  control = assert(f.service:begin(f.owner, { target = f:target(unloaded), onEnded = heard }))
  control:propose { pose = translation(4) }
  f.session.instances.interaction:requestReload {}
  f.session.runtime:drain()
  expect.falsy(control.session.live, 'replacing the provider ends its sessions')
  expect.near(x(unloaded), 0, 1e-6, 'and reverts them')
  expect.equal(
    table.concat(reasons, ' '),
    'user user target',
    'an owner that ends with the provider hears nothing, because the runtime ends it first'
  )
  expect.equal(#f.drops, 0, 'no cancellation drops')
  f:close()
end)

test('an ending owner reverts its session and frees its pointers to deliver presses again', function()
  local f = fixture()
  local surface = f:surface()
  local pointer = f:pointer()
  local control = assert(f.service:begin(f.other, { target = f:target(surface), interactor = pointer }))
  control:propose { pose = translation(2) }
  pointer:update(frame { left = true }, { surface :: any })
  expect.equal(#f.events, 0, 'a bound pointer delivers nothing')
  assert(f.later.instance):disable()
  expect.falsy(control.session.live, 'the owner ending cancels its session')
  expect.near(x(surface), 0, 1e-6, "the owner's session reverts")
  expect.equal(pointer.session, nil, 'the pointer is free')
  pointer:update(frame(), { surface :: any })
  pointer:update(frame { left = true }, { surface :: any })
  expect.equal(f.events[#f.events], 'press', 'the freed pointer presses the surface')
  f:close()
end)

test('a surface target follows whether its surface can scale now, not when the target was made', function()
  local f = fixture()
  local surface = f:surface()
  local setSize = surface.setSize
  local plain = surface :: any
  plain.setSize = nil
  local target = f:target(surface)
  expect.falsy(target.supports.scale, 'a surface without setSize cannot scale')
  expect.equal(target:state().scale, nil, 'and reports no scale')
  plain.setSize = setSize
  expect.truthy(target.supports.scale, 'it scales once it can')
  local control = assert(f.service:begin(f.owner, { target = target }))
  control:propose { scale = 3 }
  expect.equal(surface.width, 3, 'the scale applies')
  control:commit()
  f:close()
end)

test('a transform lock that engages mid-session commits it where it is', function()
  local f = fixture()
  local surface = f:surface()
  local committed = 0
  local control = assert(f.service:begin(f.owner, {
    target = f:target(surface),
    onEnded = function(_ended: interaction.SessionControl, ending: interaction.Ending)
      if ending.kind == 'commit' then
        committed += 1
      end
    end,
  }))
  control:propose { pose = translation(1) }
  surface.transformLocked = true
  control:propose { pose = translation(2) }
  expect.falsy(control.session.live, 'the lock ends the session')
  expect.equal(committed, 1, 'as a commit')
  expect.near(x(surface), 1, 1e-6, 'the target stays where the lock found it')
  expect.equal(#f.drops, 1, 'the commit drops')
  f:close()
end)

test('an interactor lost past the grace period detaches and tells the mechanism, and the last one commits', function()
  local f = fixture()
  local surface = f:surface()
  local first, second = f:pointer(), f:pointer()
  local detached: { interaction.Pointer } = {}
  local control = assert(f.service:begin(f.owner, {
    target = f:target(surface),
    interactor = first,
    onDetached = function(_ended: interaction.SessionControl, pointer: interaction.Pointer)
      detached[#detached + 1] = pointer
    end,
  }))
  expect.truthy(control:attach(second), 'the second interactor')
  control:propose { pose = translation(1) }
  second:withdraw()
  expect.equal(#control.session.interactors, 2, 'a lost interactor stays attached within the grace period')
  f.session:update(0.1)
  expect.equal(detached[1], nil, 'the grace period has not passed')
  f.session:update(0.3)
  expect.truthy(control.session.live, 'the session continues')
  expect.equal(detached[1], second, 'the mechanism hears the detached interactor')
  expect.equal(second.session, nil, 'the lost interactor is free')
  expect.equal(#control.session.interactors, 1, 'one interactor remains')
  first:destroy()
  expect.falsy(control.session.live, 'the last interactor ending commits')
  expect.near(x(surface), 1, 1e-6, 'the target stays where it was placed')
  expect.equal(#f.drops, 1, 'the commit drops')
  for _, registration in f.service:inspect().registrations do
    expect.falsy(registration.kind == 'session', 'an ended session is not inspected')
  end
  f:close()
end)

return test
