-- Compares the backdrop that large stereo targets draw at reduced resolution with one drawn directly.

local testing = require '@testing'
local cleanup = require '@lunette-plugins/lifecycle/cleanup'
local halfResolution = require '@lunette-plugins/environment/backdrop/private/rendering/half-resolution'
local aurora = require './support/aurora'
local test = testing.suite()

local WIDTH, HEIGHT = 960, 640

type Values = { number }

-- The bytes of one eye of a settled frame over a grey background, and the number of passes that prepared it.
local function capture(reduced: boolean, fadeDuration: number, eye: number): (Values, number)
  local values: Values, prepared = {}, 0
  local new = halfResolution.new
  if not reduced then
    halfResolution.new = function(): halfResolution.Renderer
      return {
        prepare = function(): halfResolution.Target?
          return nil
        end,
        composite = function(): () end,
      }
    end
  end
  local releases: { () -> () } = {}
  local function keep<T>(resource: T & { release: (any) -> () }): T
    table.insert(releases, 1, function(): ()
      resource:release()
    end)
    return resource
  end
  local ok, failure = pcall(
    aurora.withFixture,
    { motion = 0, response = 1, fadeDuration = fadeDuration },
    function(current: aurora.Fixture): ()
      current.state:setFeatures { bass = 0.6, mid = 0.6, treble = 0.6 }
      aurora.settle(current)
      local texture = keep(lovr.graphics.newTexture(WIDTH, HEIGHT, 2, {
        type = 'array',
        format = 'rgba8',
        linear = true,
        samples = 1,
        mipmaps = false,
        usage = { 'render', 'transfer' },
      }))
      local pass = keep(lovr.graphics.newPass { texture = texture, depth = false, samples = 4 })
      pass:setClear(0.2, 0.2, 0.2, 1)
      for view = 1, 2 do
        pass:setProjection(view, lovr.math.mat4():perspective(math.rad(80), WIDTH / HEIGHT, 0.1, 0))
        local x = if view == 1 then -0.032 else 0.032
        pass:setViewPose(view, lovr.math.mat4():translate(x, 0, 0):rotate(math.rad(25), 1, 0, 0), false)
      end
      local passes: { Pass } = {}
      for _, entry in current.draws do
        for _, preparation in (entry.run :: any)(pass) or {} do
          table.insert(passes, preparation)
        end
      end
      prepared = #passes
      table.insert(passes, pass)
      assert(lovr.graphics.submit(passes), 'the backdrop submits')
      local readback = keep(texture:newReadback(0, 0, eye))
      lovr.graphics.submit {}
      readback:wait()
      local image = keep(assert(readback:getImage()))
      for y = 0, HEIGHT - 1, 2 do
        for x = 0, WIDTH - 1, 2 do
          local r, g, b = image:getPixel(x, y)
          table.insert(values, r)
          table.insert(values, g)
          table.insert(values, b)
        end
      end
    end
  )
  halfResolution.new = new
  local closed, closeFailure = pcall(cleanup.run, 'reduced aurora', releases)
  assert(ok, failure)
  assert(closed, closeFailure)
  return values, prepared
end

local function difference(actual: Values, expected: Values): (number, number)
  local sum, large = 0, 0
  for index, value in expected do
    local distance = math.abs(actual[index] - value)
    sum += distance
    large += if distance > 8 / 255 then 1 else 0
  end
  return sum / #expected, large / #expected
end

-- The backdrop has two seconds to fade in before the capture.
for _, case in { { name = 'opaque', fade = 1 }, { name = 'fading', fade = 4 } } do
  test(`the reduced {case.name} backdrop looks like one drawn directly`, function(): ()
    local direct, none = capture(false, case.fade, 1)
    local reduced, one = capture(true, case.fade, 1)
    testing.expect.equal(none, 0, 'the direct backdrop prepares nothing')
    testing.expect.equal(one, 1, 'the reduced backdrop prepares its target')
    local mean, large = difference(reduced, direct)
    local other = capture(true, case.fade, 2)
    local otherMean = difference(other, (capture(false, case.fade, 2)))
    -- The grey background shows through only while the backdrop fades.
    local darkest = math.min(table.unpack(reduced, 1, 3 * WIDTH / 2))
    print('aurora reduced', case.name, mean, large, otherMean, darkest)
    testing.expect.equal(darkest > 0.01, case.name == 'fading', 'the background shows only through a fading backdrop')
    testing.expect.truthy(mean < 0.5 / 255, `the mean difference is {mean * 255} / 255`)
    testing.expect.truthy(large < 0.001, `{large * 100}% of the values differ visibly`)
    testing.expect.truthy(otherMean < 0.5 / 255, `the mean difference of the right eye is {otherMean * 255} / 255`)
    testing.expect.truthy(difference(other, reduced) > 0, 'each eye has its own view')
  end)
end

return test
