-- Covers the session phases: a hover after each applied proposal with the state its target took, a drop at the commit
-- beside the drops service's, no drop for a cancellation, a resize's drop once its client answers, and observers that
-- raise or whose owner ends.
local testing = require '@testing'
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local fixture = require './support/sessions'
local expect = testing.expect
local test = testing.suite()

type Heard = { interaction.Phase }

local function observe(f: fixture.Fixture, owner: plugin.Owner?): (Heard, plugin.Effect)
  local heard: Heard = {}
  local effect = f.service:onPhase(owner or f.owner, {
    run = function(phase: interaction.Phase): ()
      heard[#heard + 1] = phase
    end,
  })
  return heard, effect
end

local function at(x: number): Mat4
  return lovr.math.newMat4():translate(x, 0, -2)
end

test('a session publishes a hover after each proposal and a drop with the drops service at its commit', function()
  local f = fixture()
  local heard = observe(f)
  local surface = f:surface()
  local target = f:target(surface)
  local control = assert(f.service:begin(f.owner, { target = target }))
  control:propose { pose = at(0.5) }
  control:propose { pose = at(1) }
  expect.equal(#heard, 2, 'each proposal publishes a hover')
  local first, second = heard[1], heard[2]
  assert(first.kind == 'hover' and second.kind == 'hover', 'both are hovers')
  expect.equal(first.session, control.session, 'naming the session')
  expect.equal(first.session.target, target, 'whose target a layout reads')
  expect.near((assert(first.state.pose):getPosition()), 0.5, 1e-9, 'with the state the target took')
  expect.near((assert(second.state.pose):getPosition()), 1, 1e-9, 'at each proposal')
  expect.truthy(control:commit(), 'the commit ends the session')
  expect.equal(#heard, 3, 'the commit publishes one phase')
  local drop = heard[3]
  assert(drop.kind == 'drop', 'a drop')
  expect.equal(drop.target, target, 'of the target')
  expect.near((assert(drop.state.pose):getPosition()), 1, 1e-9, 'with its state at the drop')
  expect.equal(#f.drops, 1, 'beside the drop that the drops service publishes')
  expect.equal(f.drops[1].surface, surface :: any, 'for the same surface')
  f:close()
end)

test('a cancelled session publishes no drop and ends its hover', function()
  local f = fixture()
  local heard = observe(f)
  local control = assert(f.service:begin(f.owner, { target = f:target(f:surface()) }))
  control:propose { pose = at(0.5) }
  local hover = heard[1]
  assert(hover and hover.kind == 'hover', 'the proposal publishes a hover')
  expect.truthy(hover.session.live, 'whose session is live')
  control:cancel 'user'
  expect.equal(#heard, 1, 'the cancellation publishes no phase')
  expect.falsy(hover.session.live, 'and the hovered session is no longer live')
  expect.equal(#f.drops, 0, 'nor a drop')
  f:close()
end)

test('a resize that waits for its client drops once the client answers, with the size it committed', function()
  local f = fixture()
  local heard = observe(f)
  local surface = f:surface() :: any
  surface.contentWidth, surface.contentHeight, surface.resizing = 100, 50, false
  function surface:setContentSize(width: number, height: number): ()
    self.requested = { width, height }
    self.resizing = true
  end
  local control = assert(f.service:begin(f.owner, { target = f:target(surface) }))
  control:propose { contentSize = { width = 200, height = 100 } }
  expect.equal(#heard, 1, 'the request publishes a hover')
  control:commit()
  expect.equal(#heard, 1, 'a commit that waits for its client drops nothing yet')
  surface.contentWidth, surface.contentHeight, surface.resizing = 180, 90, false
  f.session:update(0.016)
  local drop = heard[2]
  assert(drop and drop.kind == 'drop', "the client's answer publishes the drop")
  local size = assert(drop.state.contentSize)
  expect.equal(size.width, 180, 'with the width the client committed')
  expect.equal(size.height, 90, 'and its height')
  expect.equal(#f.drops, 1, 'at the drop of the drops service')
  f:close()
end)

test('an observer that raises is reported, and an observer stops hearing when its owner ends', function()
  local f = fixture()
  f.service:onPhase(f.owner, {
    run = function(_phase: interaction.Phase): ()
      error 'a broken layout'
    end,
  })
  local heard, effect = observe(f)
  local control = assert(f.service:begin(f.owner, { target = f:target(f:surface()) }))
  control:propose { pose = at(0.5) }
  expect.equal(#heard, 1, 'the next observer still hears the hover')
  local reports = f:reports()
  expect.equal(#reports, 1, 'the raising observer is reported')
  expect.truthy(string.find(reports[1], 'a broken layout', 1, true), 'with its error')
  effect:dispose()
  control:propose { pose = at(1) }
  expect.equal(#heard, 1, 'a disposed observer hears nothing more')
  expect.raises(function(): ()
    f.service:onPhase(f.owner, {} :: any)
  end, 'run is a function', 'an observer without a run function is refused')
  f:close()
end)

return test
