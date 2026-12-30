-- Covers the face-button roles, which the laser maps to the buttons of a controller profile.
local testing = require '@testing'
local expect = testing.expect
local laserContract = require '@lunette-contracts/laser'
local laser = require '../'
local vrUi = require '@testing/vr-ui'

local test = testing.suite()

local function start(
  definition: testing.Definition<laser.Config>?
): (laserContract.Service, vrUi.Fixture, testing.Session)
  local native = testing.native()
  local controls = vrUi.hands(native)
  local session = testing.start {
    'theme',
    'drops',
    'focus',
    'interaction',
    { id = 'laser', definition = definition or laser.definition },
  }
  return assert(session:observe(laserContract.capability).service), controls, session
end

test('each hand reads its face-button roles through the profile buttons that Touch and Index report', function()
  local service, controls, session = start()
  controls:button('left', 'y', true)
  expect.truthy(service:faceButton('left', 'upper'), "Touch's left upper face button is y")
  expect.falsy(service:faceButton('left', 'lower'), 'the lower role is another button')
  expect.falsy(service:faceButton('right', 'upper'), 'the other hand')
  controls:button('left', 'y', false)
  controls:button('left', 'b', true)
  expect.truthy(service:faceButton('left', 'upper'), "Index's left upper face button is b")
  controls:button('right', 'a', true)
  expect.truthy(service:faceButton('right', 'lower'), 'the right lower face button is a')
  controls:tracked('right', false)
  expect.truthy(service:faceButton('right', 'lower'), 'tracking is not consulted')
  session:close()
end)

test('configuration maps the roles to a profile without face buttons', function()
  local service, controls, session = start(laser.define {
    name = 'wand-laser',
    faceButtons = { lower = { 'touchpad' }, upper = { 'menu' } },
  })
  controls:button('left', 'menu', true)
  expect.truthy(service:faceButton('left', 'upper'), 'the menu button is the upper role')
  controls:button('left', 'menu', false)
  controls:button('left', 'y', true)
  expect.falsy(service:faceButton('left', 'upper'), 'y is no longer a face button')
  expect.raises(function()
    service:faceButton('left', 'middle' :: any)
  end, 'the role is lower or upper')
  session:close()
end)

return test
