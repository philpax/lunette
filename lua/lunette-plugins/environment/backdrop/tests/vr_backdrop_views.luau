local testing = require '@testing'
local fixture = require './support/source-controls'
local expect = testing.expect
local test = testing.suite()

local VIEWS = 'body/response/content/views/'

-- The most instances of a view's draws, which its shader tells apart from the panel's.
local function instances(env: fixture.Environment, uniform: string): number
  local current, most = false, 0
  for _, call in env.native.events.draw do
    if call[1] == 'setShader' then
      current = false
    elseif call[1] == 'send' and call[2] == uniform then
      current = true
    elseif call[1] == 'draw' and current then
      most = math.max(most, call[call.n] :: number)
    end
  end
  return most
end

test('the control panel draws the sky model and the skyline as volumes every frame only while open', function()
  local env = fixture.boot()
  env.running:step(0)
  table.clear(env.native.events.draw)
  env.running:draw()
  expect.equal(#env.view.models, 0, 'the closed panel draws neither view')
  fixture.open(env)
  expect.truthy(fixture.visible(env), 'the panel is open')
  local modelNode = fixture.node(env, VIEWS .. 'model')
  expect.truthy(fixture.node(env, VIEWS .. 'skyline'), 'the skyline is on the panel')
  table.clear(env.native.events.draw)
  env.running:draw()
  expect.equal(#env.view.models, 1, 'the model draws the backdrop in miniature')
  local drawn = env.view.models[1]
  expect.truthy(drawn.radius > 0 and drawn.radius <= modelNode.bounds.width / 2, 'the model fits its node')
  expect.equal(drawn.opacity, 1)
  expect.truthy(instances(env, 'skylineLevels') >= 16, 'the skyline draws a pair of columns for every band')
  expect.truthy(instances(env, 'marks') >= 12, 'the model marks each sector edge')
  env.running:draw()
  expect.equal(#env.view.models, 2, 'the model draws again without the panel changing')
  expect.equal(fixture.node(env, 'body/response/content/onsets').props.text, 'Silent.', 'the caption reports silence')
  fixture.click(env, 'body/reactive')
  env.running:step(0)
  expect.equal(fixture.node(env, 'body/response/content/onsets').props.text, 'Audio reactivity is off.')
  env.running:close()
end)

return test
