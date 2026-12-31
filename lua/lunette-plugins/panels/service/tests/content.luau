local testing = require '@testing'
local expect = testing.expect
local contract = require '@lunette-contracts/panels'

local test = testing.suite()

type Environment = {
  native: testing.Native,
  session: testing.Session,
  panels: contract.Service,
  owner: testing.Context,
}

local function start(): Environment
  local native = testing.native()
  local session = testing.start {
    'theme',
    { id = 'panels', definition = require('../').definition },
  }
  local observed = session:observe(contract.capability)
  return { native = native, session = session, panels = observed.service, owner = observed.context }
end

local function request(panel: contract.Panel, width: number, height: number, metres: number?): ()
  local setContentSize = panel.setContentSize
  assert(setContentSize, 'a window panel requests a content size')
  setContentSize(panel, width, height, metres)
end

test('a window panel keeps its width as its client resizes itself, and follows its content once resized', function()
  local env = start()
  local window = env.native.newWindow(1)
  window.width, window.height = 800, 600
  local panel = env.panels:fromWindow(env.owner, window, { width = 0.8 })
  expect.near(panel.height, 0.6, 1e-12, 'the height follows the aspect')
  expect.equal(panel.contentWidth, 800, 'the content width in logical pixels')
  window.width, window.height = 1200, 400
  env.panels:update()
  expect.equal(panel.width, 0.8, 'a client that resizes itself keeps the width its creator gave')
  expect.near(panel.height, 0.8 / 3, 1e-12, 'and the height follows the new aspect')
  request(panel, 1200, 800)
  window:answer(1200, 800)
  env.panels:update()
  expect.near(panel.width, 0.8, 1e-12, 'a resize keeps the density of the width')
  expect.near(panel.height, 0.8 * 800 / 1200, 1e-12, 'so the height grows with its pixels')
  panel:setSize(1.6)
  expect.equal(panel.width, 1.6, 'a scale sets the width exactly')
  expect.equal(panel.contentWidth, 1200, 'a scale keeps the content size')
  window.width, window.height = 600, 400
  env.panels:update()
  expect.near(panel.width, 0.8, 1e-12, 'a resized panel follows its client at the scaled density')
  expect.near(panel.height, 0.8 * 400 / 600, 1e-12, 'in both dimensions')
  env.session:close()
end)

test('a scale changes how much larger than usual a panel shows its content, and a resize does not', function()
  local env = start()
  local window = env.native.newWindow(1)
  window.width, window.height = 900, 600
  local panel = env.panels:fromWindow(env.owner, window)
  expect.near(panel:magnification(), 1, 1e-12, 'a window opens at its usual size')
  panel:setSize(panel.width * 1.5)
  expect.near(panel:magnification(), 1.5, 1e-12, 'a scale shows it larger')
  request(panel, 1200, 1300)
  env.panels:update()
  expect.near(panel:magnification(), 1.5, 1e-12, 'a resize leaves it before the client answers')
  window:answer(1190, 1300)
  expect.near(panel:magnification(), 1.5, 1e-12, 'between the answer and the update that follows it')
  env.panels:update()
  expect.near(panel:magnification(), 1.5, 1e-12, 'and after')
  request(panel, 2380, 2600, panel.width)
  window:answer(2380, 2600)
  env.panels:update()
  expect.near(panel:magnification(), 0.75, 1e-12, 'twice the density shows it half as large')

  local mirror = env.panels:fromMonitor(env.owner, env.native.newMonitor 'screen-a', { width = 2 })
  expect.equal(mirror:magnification(), 1, 'a mirror opens at its usual size, whatever width that is')
  mirror:setSize(3)
  expect.equal(mirror:magnification(), 1.5, 'and a scale shows it larger')
  env.session:close()
end)

test('a request asks for whole pixels within the client hints and waits for its answer', function()
  local env = start()
  local window = env.native.newWindow(2)
  window.width, window.height = 800, 600
  window.minWidth, window.minHeight, window.maxWidth, window.maxHeight = 400, 300, 1600, 1200
  local panel = env.panels:fromWindow(env.owner, window, { width = 0.8 })
  local limits = assert(panel.contentLimits)(panel)
  expect.equal(limits.minWidth, 400, 'the least width')
  expect.equal(limits.maxHeight, 1200, 'the greatest height')
  expect.truthy(limits.whole, 'a window counts whole pixels')
  request(panel, 2000.4, 100.6)
  expect.equal(window.requests[1].width, 1600, 'the width lowered to the maximum')
  expect.equal(window.requests[1].height, 300, 'the height raised to the minimum')
  expect.truthy(panel.resizing, 'the panel waits for the client')
  expect.equal(panel.width, 0.8, 'the panel keeps its size until the client commits')
  window:answer(1600, 300)
  env.panels:update()
  expect.falsy(panel.resizing, 'the answer settles the request')
  expect.near(panel.width, 1.6, 1e-12, 'the committed width at the kept density')
  expect.near(panel.height, 0.3, 1e-12, 'the committed height at the kept density')
  env.session:close()
end)

test('a client that answers with another size settles the request at that size', function()
  local env = start()
  local window = env.native.newWindow(3)
  window.width, window.height = 800, 600
  local panel = env.panels:fromWindow(env.owner, window, { height = 0.6 })
  request(panel, 1000, 700)
  window.width, window.height = 1000, 700
  env.panels:update()
  expect.truthy(panel.resizing, 'a size that arrives before the answer leaves the request waiting')
  -- A terminal rounds its size to whole character cells.
  window:answer(996, 690)
  env.panels:update()
  expect.falsy(panel.resizing, 'the answer settles the request whatever size it carries')
  expect.near(panel.width, 0.996, 1e-12, 'the width of the size the client chose')
  expect.near(panel.height, 0.69, 1e-12, 'the height of the size the client chose')
  window.width, window.height = 1000, 700
  env.panels:update()
  expect.near(panel.width, 1, 1e-12, 'a settled request leaves the panel following its client at its density')
  env.session:close()
end)

test('a new size in metres or the interaction deadline stops a panel waiting for its client', function()
  local env = start()
  local window = env.native.newWindow(8)
  window.width, window.height = 800, 600
  local panel = env.panels:fromWindow(env.owner, window, { width = 0.8 })
  request(panel, 1000, 600, 2)
  expect.truthy(panel.resizing, 'the request waits')
  panel:setSize(0.8)
  expect.falsy(panel.resizing, 'a scale replaces the request')
  window:answer(1000, 600)
  env.panels:update()
  expect.near(panel.width, 1, 1e-12, 'the commit takes the scaled density, not the width the request named')
  request(panel, 1200, 600)
  expect.truthy(panel.resizing, 'the next request waits')
  assert(panel.abandonResize)(panel)
  expect.falsy(panel.resizing, 'the interaction service stops the wait at its deadline')
  expect.truthy(window.configuring, 'whether or not the client ever answers')
  env.session:close()
end)

test('a request with a width in metres sets the density and lands on that width exactly', function()
  local env = start()
  local window = env.native.newWindow(4)
  window.width, window.height = 800, 600
  local panel = env.panels:fromWindow(env.owner, window, { width = 0.8, height = 0.3 })
  request(panel, 1000, 300, 0.7)
  window:answer(1000, 300)
  env.panels:update()
  expect.equal(panel.width, 0.7, 'the width in metres of the request')
  expect.near(panel.height, 0.21, 1e-12, 'the height at that density')
  window.width, window.height = 2000, 300
  env.panels:update()
  expect.near(panel.width, 1.4, 1e-12, 'a later commit keeps the density, not the fixed size')
  env.session:close()
end)

test('a panel has the width that a request gives while its client catches up, at whatever size', function()
  local env = start()
  local window = env.native.newWindow(9)
  window.width, window.height = 800, 600
  local panel = env.panels:fromWindow(env.owner, window, { width = 0.8 })
  request(panel, 1600, 1200, 0.8)
  env.panels:update()
  expect.equal(panel.width, 0.8, 'before the client has drawn anything new')
  expect.near(panel.height, 0.6, 1e-12, 'nor does the height change')
  -- A client that lags behind a drag commits the sizes it was asked for earlier.
  window.width, window.height = 1200, 900
  env.panels:update()
  expect.equal(panel.width, 0.8, 'while it draws an earlier size')
  window:answer(1590, 1200)
  env.panels:update()
  expect.near(panel.width, 1590 / 2000, 1e-12, 'its answer takes the density that the request gives')
  env.session:close()
end)

test('a fixed panel that is resized keeps the density of its width', function()
  local env = start()
  local window = env.native.newWindow(5)
  window.width, window.height = 800, 600
  local panel = env.panels:fromWindow(env.owner, window, { width = 1.6, height = 0.6 })
  request(panel, 400, 600)
  window:answer(400, 600)
  env.panels:update()
  expect.near(panel.width, 0.8, 1e-12, 'the width at five hundred pixels a metre')
  expect.near(panel.height, 1.2, 1e-12, 'the height at the same density')
  env.session:close()
end)

test('a window panel created with a content size asks for it at the density its width gives', function()
  local env = start()
  local window = env.native.newWindow(6)
  window.width, window.height = 640, 480
  local panel = env.panels:fromWindow(env.owner, window, { width = 1, contentWidth = 2000, contentHeight = 1000 })
  expect.equal(window.requests[1].width, 2000, 'the requested width')
  expect.equal(window.requests[1].height, 1000, 'the requested height')
  window:answer(2000, 1000)
  env.panels:update()
  expect.equal(panel.width, 1, 'the width given with the content size')
  expect.near(panel.height, 0.5, 1e-12, 'the height at that density')
  local tall = env.native.newWindow(7)
  local fromHeight = env.panels:fromWindow(env.owner, tall, { height = 0.5, contentWidth = 400, contentHeight = 200 })
  tall:answer(400, 200)
  env.panels:update()
  expect.near(fromHeight.width, 1, 1e-12, 'a height alone gives the density of a content request')
  expect.raises(function()
    env.panels:fromMonitor(env.owner, env.native.newMonitor 'm', { contentWidth = 10, contentHeight = 10 })
  end, 'only a window panel', 'a monitor with a content size')
  env.session:close()
end)

return test
