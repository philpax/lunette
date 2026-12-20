-- Covers the hide panels binding, a double tap of the left hand's upper face button through the laser's mapping.
local testing = require '@testing'
local expect = testing.expect
local menu = require '@lunette-contracts/menu'
local bindings = require '@lunette-contracts/bindings'
local adapter = require '@lunette-plugin/adapter'
local laser = require '@lunette-plugins/input/laser'
local vrUi = require '@testing/vr-ui'
local actions = require('../').definition

local test = testing.suite()

local function selected(service: menu.Service): boolean
  for _, descriptor in service:list() do
    if descriptor.id == 'desktop/panels/hide' then
      return descriptor.selected == true
    end
  end
  error 'Hide panels is not listed'
end

local function boot(laserDefinition: testing.Definition<laser.Config>?): (vrUi.Fixture, menu.Service)
  local running = vrUi.boot {
    'frame',
    'theme',
    'surfaces',
    'drops',
    'focus',
    'panels',
    'menu',
    'bindings',
    'interaction',
    { id = 'laser', definition = laserDefinition or laser.definition },
    { id = 'desktop/actions', definition = actions },
  }
  running:tracked('left', true)
  running:step()
  return running, assert(running.session:observe(menu.capability).service)
end

local function tap(running: vrUi.Fixture, button: string): ()
  running:button('left', button, true)
  running:step(0.05)
  running:button('left', button, false)
  running:step(0.05)
end

test('a double tap of the left upper face button hides the panels, whichever profile button it is', function()
  local running, service =
    boot(laser.define { name = 'wand-laser', faceButtons = { lower = { 'touchpad' }, upper = { 'menu' } } })
  tap(running, 'y')
  tap(running, 'y')
  expect.falsy(selected(service), 'y is not a face button of this profile')
  tap(running, 'menu')
  tap(running, 'menu')
  expect.truthy(selected(service), 'the mapped upper face button hides the panels')
  running:close()
end)

test('the hide panels binding does nothing while an earlier entry holds its input', function()
  local rival = adapter.define {
    name = 'rival',
    requires = { bindings.capability },
    init = function(context: adapter.Context)
      context:require(bindings.capability):register(context, {
        name = 'taps',
        description = 'Takes the double tap first.',
        context = 'always',
        controllers = {
          inputs = { { kind = 'controller', controls = { 'upper-face' }, gestures = { 'double-tap' } } },
        },
      })
    end,
  }
  local running = vrUi.boot {
    'frame',
    'theme',
    'surfaces',
    'drops',
    'focus',
    'panels',
    'menu',
    'bindings',
    'interaction',
    'laser',
    { id = 'rival', definition = rival },
    { id = 'desktop/actions', definition = actions },
  }
  local service = assert(running.session:observe(menu.capability).service)
  running:tracked('left', true)
  running:step()
  tap(running, 'y')
  tap(running, 'y')
  expect.falsy(selected(service), 'the refused binding does not act')
  running.session.instances.rival:disable()
  running:step(1)
  tap(running, 'y')
  tap(running, 'y')
  expect.truthy(selected(service), 'without the earlier entry, the binding acts')
  running:close()
end)

return test
