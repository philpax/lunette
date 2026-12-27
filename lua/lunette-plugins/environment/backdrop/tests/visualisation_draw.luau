local testing = require '@testing'
local fixture = require './support/visuals'
local marks = require './support/marks'
local model = require '../private/rendering/model'
local scene = require '../private/visualisation/scene'
local shader = require '../private/visualisation/shader'
local expect = testing.expect
local test = testing.suite()

local function same(actual: { number }, expected: { number }, what: string): ()
  expect.equal(#actual, #expected, what .. ' count')
  for index, value in expected do
    expect.near(actual[index], value, 1e-9, `{what} {index}`)
  end
end

-- What the skyline draws now, checked against the sources and the volume.
local function skylineIsCurrent(env: fixture.Environment, draw: fixture.VolumeDraw): ()
  local result = env.draw(draw)
  local sent, volume, palette, history = result.sent, env.volume, env.sources.palette, env.sources.history
  same(sent.viewShown, { 1 - volume.scrim, volume.opacity }, 'the scrim and opacity')
  same(sent.skylineSize, { volume.width * 0.94, volume.height * 0.9, volume.depth, history.rows }, 'the size')
  same(sent.skylineLevels, history.levels, 'the levels')
  same(sent.skylineCaps, scene.caps(env.sources.observed.raw, {}), 'the caps')
  same(sent.skylineBass, palette.bass, 'the bass colour')
  same(sent.skylineMid, palette.mid, 'the mid colour')
  same(sent.skylineTreble, palette.treble, 'the treble colour')
  local calls = env.drawn(result)
  expect.equal(#calls, 1, 'one draw holds the skyline')
  local boxes = history.rows * scene.COLUMNS + model.SPECTRUM_BANDS
  expect.equal(calls[1][calls[1].n], boxes, 'a box for every column sampled and every cap')
end

test('each draw of the skyline shows the sources and the volume as they are then', function()
  local env = fixture.new()
  local first, second = env.visual('skyline', env.node()), env.visual('skyline', env.node())
  skylineIsCurrent(env, first)
  scene.push(env.sources.history, fixture.frame(0.8, 0.2))
  skylineIsCurrent(env, first)
  env.sources.observed = { raw = { 0, 0.8 }, frame = fixture.frame(0.3, 0) }
  env.sources.palette.bass[1] = 1
  skylineIsCurrent(env, second)
  env.volume.width, env.volume.height, env.volume.depth = 0.5, 0.1, 0.02
  env.volume.opacity, env.volume.scrim = 0.3, 0.1
  skylineIsCurrent(env, first)
  env.sources.history = scene.newHistory()
  skylineIsCurrent(env, second)
  env.close()
end)

test('each draw of the model shows the onsets, orientation, theme, and opacity as they are then', function()
  local env = fixture.new()
  local node = env.node()
  local draw = env.visual('model', node)
  local before = env.draw(draw)
  local calls = env.drawn(before)
  expect.equal(#calls, 2, 'the ground and the marks are a draw each')
  expect.equal(calls[1][1], 'cylinder', 'the ground is beneath the marks')
  -- The views share a shader, so each draw says which shape it is and does not depend on the draw before it.
  local shapes: { number } = {}
  local shape = -1
  for _, call in before.calls do
    if call[1] == 'send' and call[2] == 'viewShape' then
      shape = call[3] :: number
    elseif call.draw then
      table.insert(shapes, shape)
      shape = -1
    end
  end
  same(shapes, { shader.PLAIN, shader.MARKS }, 'the shape of each draw')
  expect.equal(calls[2][calls[2].n], 12 + 3 + 1 + 1, 'the ticks, the anchor with its bounds, the facing, and the head')
  node.theme = { colors = { accent = { 0.8, 0.2, 0.1, 0.5 } }, radii = { control = 0.01 } } :: any
  env.sources.observed = {
    raw = {},
    facing = 0.1,
    anchor = 0.75,
    frame = fixture.frame(0, 0, {
      { band = 'bass', position = 0.25, lifetime = 1, age = 0.5, strength = 0.8, frequency = 0.5 },
    }),
  }
  env.volume.pose:rotate(0.7, 0, 1, 0)
  local after = env.draw(draw)
  calls = env.drawn(after)
  expect.equal(calls[2][calls[2].n], 18, 'and the live onset')
  local shown = marks.read(after.sent.marks, 18)
  local red, green, blue = lovr.math.gammaToLinear(0.8, 0.2, 0.1)
  same(shown[13].color, { red, green, blue, 0.5 }, 'the accent of the current theme')
  expect.near(shown[13].to.x, -1.08, 1e-6, 'the current anchor')
  expect.near(shown[18].from.x, 0.5, 1e-6, 'the onset on its ring')
  same(after.sent.viewShown, { 1 - env.volume.scrim, env.volume.opacity }, 'the scrim and opacity')
  local turned = vector.create(calls[2].transform:mul(1, 0, 0)) - vector.create(calls[2].transform:mul(0, 0, 0))
  local expected = lovr.math.newMat4():rotate(math.pi / 4, 1, 0, 0):rotate(-0.7, 0, 1, 0)
  local x, y, z = expected:mul(1, 0, 0)
  expect.near(vector.magnitude(turned - vector.create(x, y, z)), 0, 1e-6, 'the model undoes the volume orientation')
  local radius = math.min(env.volume.width, env.volume.height, env.volume.depth) / 2 / 1.4
  expect.near(calls[2][6] :: number, radius, 1e-9, 'the marks have the radius of the miniature')
  expect.equal(env.miniature.radius, radius)
  expect.equal(env.miniature.frame, env.sources.observed.frame)
  expect.equal(env.miniature.facing, 0.1)
  expect.equal(env.miniature.opacity, env.volume.opacity * (1 - env.volume.scrim))
  env.close()
end)

test('the views share the meshes and the shader that the first draw makes and the owner releases', function()
  local env = fixture.new()
  local recorder = env.native.events.render
  local skyline, sky = env.visual('skyline', env.node()), env.visual('model', env.node())
  expect.equal(#recorder.meshAcquisitions + #recorder.shaderAcquisitions, 0, 'a view that is never drawn costs nothing')
  recorder.shaderFailure = 'injected shader failure'
  expect.raises(function()
    env.draw(skyline)
  end, 'injected shader failure')
  recorder:assertResourcesReleased()
  expect.equal(#env.effects, 0, 'a failed draw leaves nothing to release')
  env.draw(skyline)
  local meshes, shaders = #recorder.meshAcquisitions, #recorder.shaderAcquisitions
  env.draw(sky)
  env.draw(skyline)
  expect.equal(#recorder.meshAcquisitions, meshes, 'later draws make no mesh')
  expect.equal(shaders, 1, 'one shader draws both views')
  expect.equal(#recorder.shaderAcquisitions, shaders, 'later draws make no shader')
  expect.equal(#env.effects, 1)
  env.close()
  recorder:assertResourcesReleased()
end)

return test
