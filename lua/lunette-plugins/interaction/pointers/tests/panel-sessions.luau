-- Covers sessions on panels: a closed or hidden panel or a transform lock ends its session at once, replacing the
-- panels provider ends it with the target reason, and the target cache does not keep a surface alive.
local testing = require '@testing'
local lunette = require '@lunette'
local panelsContract = require '@lunette-contracts/panels'
local interaction = require '@lunette-contracts/interaction'
local expect = testing.expect
local test = testing.suite()

type Environment = {
  session: testing.Session,
  panels: testing.Observed<panelsContract.Service>,
  service: interaction.Service,
  owner: testing.Context,
  panel: (Environment) -> panelsContract.Panel,
}

local function start(): Environment
  local native = testing.native()
  local seat = lunette.newSeat { name = 'panel-sessions' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  local session = testing.start { 'theme', 'panels', 'drops', 'focus', 'interaction' }
  local observed = session:observe(interaction.capability)
  local env: Environment = {
    session = session,
    panels = session:observe(panelsContract.capability),
    service = assert(observed.service),
    owner = assert(observed.context),
  } :: any
  local windows = 60
  function env:panel(): panelsContract.Panel
    windows += 1
    local panels = self.panels
    return assert(panels.service):fromWindow(assert(panels.context), native.newWindow(windows), {
      pose = lovr.math.newMat4():translate(0, 0, -2),
      height = 1,
    })
  end
  return env
end

local function begin(env: Environment, panel: panelsContract.Panel, endings: { string }): interaction.SessionControl
  return assert(env.service:begin(env.owner, {
    target = assert(env.service:targetFor(panel :: any)),
    onEnded = function(_ended: interaction.SessionControl, ending: interaction.Ending)
      endings[#endings + 1] = if ending.kind == 'cancel' then ending.reason else ending.kind
    end,
  }))
end

test('a closed panel cancels its session at once, and a transform lock commits it at once', function()
  local env = start()
  local endings: { string } = {}
  local closing = env:panel()
  local control = begin(env, closing, endings)
  control:propose { pose = lovr.math.newMat4():translate(1, 0, -2) }
  closing:destroy(assert(env.panels.context))
  expect.falsy(control.session.live, 'the removal ends the session without another frame')
  expect.equal(endings[1], 'target', 'with the target reason')

  local locking = env:panel()
  control = begin(env, locking, endings)
  control:propose { pose = lovr.math.newMat4():translate(1, 0, -2) }
  expect.truthy(locking:setTransformLocked(assert(env.panels.context), true), 'the lock applies')
  expect.falsy(control.session.live, 'the lock ends the session without another frame')
  expect.equal(endings[2], 'commit', 'as a commit')
  expect.near((locking.pose:getPosition()), 1, 1e-6, 'where the lock found the panel')
  env.session:close()
end)

test('hiding a panel cancels its session at once with the hidden reason and reverts it', function()
  local env = start()
  local endings: { string } = {}
  local hiding = env:panel()
  local control = begin(env, hiding, endings)
  control:propose { pose = lovr.math.newMat4():translate(1, 0, -2) }
  local hidden = hiding:setHidden(assert(env.panels.context), true)
  expect.falsy(control.session.live, 'hiding ends the session without another frame')
  expect.equal(endings[1], 'hidden', 'with the hidden reason')
  expect.near((hiding.pose:getPosition()), 0, 1e-6, 'and reverts the move')
  expect.equal(
    env.service:begin(env.owner, { target = assert(env.service:targetFor(hiding :: any)) }),
    nil,
    'a hidden panel refuses a session'
  )
  hidden:dispose()
  env.session:close()
end)

test('replacing the panels provider ends a panel session with the target reason', function()
  local env = start()
  local endings: { string } = {}
  local panel = env:panel()
  local control = begin(env, panel, endings)
  local target = control.session.target
  env.session.instances.panels:disable()
  env.session.runtime:drain()
  expect.equal(env.service:sessionOf(target), nil, 'the dead panel has no session')
  expect.falsy(control.session.live, 'the session ended')
  expect.equal(table.concat(endings, ' '), 'target', 'with the target reason, not the provider reason')
  env.session:close()
end)

test('a surface target that nothing holds lets its surface be collected', function()
  local env = start()
  local watched: { [unknown]: boolean } = setmetatable({}, { __mode = 'k' }) :: any
  local function make(): ()
    local surface = {
      dead = false,
      pose = lovr.math.newMat4(),
      raycast = function(): (number?, number?, number?)
        return nil, nil, nil
      end,
      setPose = function() end,
    }
    watched[surface] = true
    expect.truthy(env.service:targetFor(surface :: any), 'the surface has a target')
  end
  make()
  collectgarbage 'collect'
  collectgarbage 'collect'
  expect.equal(next(watched), nil, 'the cached target does not keep the surface')
  env.session:close()
end)

return test
