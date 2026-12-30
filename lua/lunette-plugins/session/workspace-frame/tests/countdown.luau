-- Covers the countdown of a lying-down recenter: it shows in front of the head for three seconds, takes the head as it is
-- when the countdown runs out rather than when the wrist menu's action ran, waits for a head that lost tracking, and
-- leaves a level recenter immediate.
local testing = require '@testing'
local menu = require '@lunette-contracts/menu'
local workspaceFrame = require '@lunette-contracts/workspace-frame'
local expect = testing.expect
local test = testing.suite()

local RECENTER = 'workspace-frame/recenter'

type Environment = {
  session: testing.Session,
  native: testing.Native,
  frames: workspaceFrame.Service,
  actions: menu.Service,
}

local function boot(lyingDown: boolean): Environment
  local native = testing.native()
  lovr.headset.getRecenterStatus = function(): string
    return 'unsupported'
  end
  local session = testing.boot({
    'frame',
    'menu',
    { id = 'workspace-frame', definition = require('../').definition, config = { lyingDown = lyingDown } },
  }, { native = native })
  return {
    session = session,
    native = native,
    frames = assert(session:observe(workspaceFrame.capability).service),
    actions = assert(session:observe(menu.capability).service),
  }
end

-- What the frame draws now, and whether each text lies ahead of the head.
local function shown(env: Environment): string
  table.clear(env.native.events.draw)
  env.session:draw()
  local words: { string } = {}
  for _, call in env.native.events.draw do
    if call[1] == 'text' then
      words[#words + 1] = call[2] :: string
      local place = lovr.math.newMat4(env.native.events.headPose):invert():mul(call.transform)
      local x, y, z = place:getPosition()
      expect.near(math.abs(x) + math.abs(y) + math.abs(z), 0, 1e-5, 'the text is placed from the head')
    end
  end
  return table.concat(words, ' | ')
end

-- The frame's up in runtime space.
local function up(env: Environment): vector
  return vector.create(env.frames:current():mul(0, 1, 0, 0))
end

test('a lying-down recenter counts down in view, and takes the head as it is at the end', function()
  local env = boot(true)
  -- The user looks down at the wrist menu, and then back up at the ceiling.
  env.native.events.headPose:set(lovr.math.newMat4():translate(0, 0.5, 0):rotate(-0.6, 1, 0, 0))
  expect.equal(shown(env), '', 'nothing shows before the action')
  expect.equal(env.actions:invoke(RECENTER).kind, 'invoked', 'the action runs')
  env.session:update(0.01)
  expect.truthy(string.find(shown(env), '3', 1, true), 'the countdown starts at three')
  local ceiling = lovr.math.newMat4():translate(0, 0.5, 0):rotate(1.4, 1, 0, 0)
  env.native.events.headPose:set(ceiling)
  env.session:update(1.5)
  expect.truthy(string.find(shown(env), '2', 1, true), 'and follows the head as it counts')
  expect.near(up(env).y, 1, 1e-6, 'the frame has not moved yet')
  expect.equal(env.actions:invoke(RECENTER).kind, 'unavailable', 'a second request waits for the first')
  env.session:update(1.6)
  local wanted = vector.create(ceiling:mul(0, 1, 0, 0))
  expect.near(vector.dot(up(env), wanted), 1, 1e-5, 'the frame takes the view at the end of the countdown')
  expect.equal(shown(env), '', 'and the countdown is gone')
  env.session:close()
end)

test('a head that loses tracking at the end of the countdown is sampled once it returns', function()
  local env = boot(true)
  env.actions:invoke(RECENTER)
  env.session:update(0.01)
  env.native.events.headTracked = false
  env.session:update(3)
  expect.near(up(env).y, 1, 1e-6, 'no sample, no recenter')
  env.native.events.headPose:set(lovr.math.newMat4():translate(0, 0.5, 0):rotate(1.4, 1, 0, 0))
  env.native.events.headTracked = true
  env.session:update(0.01)
  expect.truthy(up(env).y < 0.5, 'the returned head sets the frame')
  env.session:close()
end)

test('a level recenter is immediate and shows no countdown', function()
  local env = boot(false)
  env.native.events.headPose:set(lovr.math.newMat4():translate(1, 1.6, -2))
  env.actions:invoke(RECENTER)
  env.session:update(0.01)
  local x, _, z = env.frames:current():getPosition()
  expect.near(vector.magnitude(vector.create(x - 1, 0, z + 2)), 0, 1e-5, 'the frame moves at the next frame')
  expect.equal(shown(env), '', 'without a countdown')
  env.session:close()
end)

return test
