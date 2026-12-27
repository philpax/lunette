-- Covers the hide panels binding, a double tap of the left hand's upper face button through the laser's mapping.
local testing = require '@testing'
local expect = testing.expect
local menu = require '@lunette-contracts/menu'
local bindings = require '@lunette-contracts/bindings'
local adapter = require '@lunette-plugin/adapter'
local laser = require '@lunette-plugins/input/laser'
local laserContract = require '@lunette-contracts/laser'
local panels = require '@lunette-contracts/panels'
local frame = require '@lunette-contracts/frame'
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
        title = 'Test',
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

test('a double tap during a left controller grab neither hides the panels nor ends the grab', function()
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
    'desktop/grab',
    'desktop/snapping',
    {
      id = 'laser',
      definition = laser.definition,
      config = { filter = { enabled = false }, gain = { enabled = false } },
    },
    { id = 'desktop/actions', definition = actions },
  }
  local session = assert(running.session)
  local service = assert(session:observe(menu.capability).service)
  local panelService = session:observe(panels.capability)
  local panel = panelService.service:fromWindow(panelService.context, running.native.newWindow(301), {
    pose = lovr.math.newMat4():translate(0, 0, -2),
    height = 1,
  })
  local beams = session:observe(laserContract.capability)
  local left = beams.service:attach(beams.context)[1]
  local frames = session:observe(frame.capability)
  frames.service:onUpdate(frames.context, {
    phase = 'pointing',
    run = function(_dt: number): ()
      beams.service:update { panel }
    end,
  })
  running:pose('right', lovr.math.newMat4():translate(-5, 0, 0))
  running:pose('left', lovr.math.newMat4())
  running:tracked('left', true)
  running:step()
  running:button('left', 'grip', true)
  running:step()
  local grab = assert(left.pointer.session, 'the left grip grabs the panel')
  tap(running, 'y')
  tap(running, 'y')
  expect.truthy(grab.live, 'the grab goes on')
  expect.falsy(selected(service), 'the increment hold of the session shadows the double tap')
  running:button('left', 'grip', false)
  running:step()
  expect.falsy(grab.live, 'the released grip commits')
  tap(running, 'y')
  expect.falsy(selected(service), 'a tap during the grab does not pair with one after it')
  tap(running, 'y')
  expect.truthy(selected(service), 'after the grab, a double tap hides the panels')
  running:close()
end)

return test
