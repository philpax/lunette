-- Covers how a titlebar scales with its panel: a panel at its usual size has the theme's header, a scale makes the bar,
-- its outline, and its gap larger or smaller with the panel, a resize at a constant density leaves the bar's size, and
-- limits hold the bar at a size that can be read and used.
local testing = require '@testing'
local panels = require '@lunette-contracts/panels'
local uiHost = require '@lunette-contracts/ui-host'
local vocabulary = require '@lunette-contracts/vocabulary'
local vrUi = require '@testing/vr-ui'
local fixture = require '@testing/ui-host'
local band = require '../private/band'
local expect = testing.expect
local test = testing.suite()

type Environment = {
  running: vrUi.Fixture,
  registry: panels.Service,
  host: uiHost.Service,
  source: testing.Window,
  window: panels.Panel,
  mirror: panels.Panel,
  closeRequests: number,
}

local WINDOW = 'desktop/decorations/window/7'
local MONITOR = 'desktop/decorations/monitor/screen-a'

local function boot(): Environment
  local native = testing.native()
  local monitor = native.newMonitor 'screen-a'
  native.events.monitors = { monitor }
  local running = vrUi.boot({
    'frame',
    'surfaces',
    'drops',
    'focus',
    'interaction',
    'desktop/grab',
    'theme',
    'laser',
    'keyboard',
    'desktop/pointing',
    'panels',
    'ui-host',
    'ui-standard',
    'desktop/render',
    'desktop/decorations',
    'desktop/monitors',
  }, { native = native })
  local registry = running.session:observe(panels.capability)
  local env: Environment = {
    running = running,
    registry = registry.service,
    host = assert(running.session:observe(uiHost.capability).service),
    source = native.newWindow(7),
    closeRequests = 0,
  } :: any
  function env.source.close(_self: testing.Window): boolean
    env.closeRequests += 1
    return true
  end
  -- 1000 by 500 logical pixels, which open at the usual density.
  env.window = registry.service:fromWindow(registry.context, env.source, {
    pose = lovr.math.newMat4():translate(-2, 1, -2),
  })
  running:step()
  env.mirror = assert(registry.service:forSource(monitor))
  env.mirror:setPose(lovr.math.newMat4():translate(3, 1, -2))
  running:step()
  running:step()
  return env
end

local function settle(env: Environment): ()
  env.running:step()
  env.running:step()
end

local function barOf(env: Environment, name: string): uiHost.Panel
  for _, entry in env.host:panels() do
    if entry.panel.name == name then
      return entry.panel
    end
  end
  error(`no titlebar {name}`)
end

local function surfaceOf(env: Environment, name: string): vocabulary.Surface
  return assert(barOf(env, name):surface())
end

local function height(env: Environment, name: string): number
  return assert(surfaceOf(env, name).height)
end

-- The header that the panel's own outline leaves room for.
local function outlined(env: Environment, panel: panels.Panel): { [string]: any }
  for _, registration in env.registry:inspect().registrations do
    if registration.source == 'panels.attachFrame' and registration.details.sourceId == panel.source.id then
      return registration.details
    end
  end
  error 'the panel has no outline'
end

test('panels at their usual size have the header of the theme', function()
  local env = boot()
  local header = env.host:theme().sizes.header
  expect.near(height(env, WINDOW), header, 1e-6, 'a window that opened at its density')
  expect.near(height(env, MONITOR), header, 1e-6, 'a mirror that opened at its width')
  expect.near(assert(surfaceOf(env, WINDOW).width), env.window.width, 1e-6, 'as wide as the panel')
  env.running:close()
end)

test('a scale makes the bar, its text, and its outline larger or smaller with the panel', function()
  local env = boot()
  local theme = env.host:theme()
  local layout = barOf(env, WINDOW):size()
  for _, case in { { env.window, WINDOW }, { env.mirror, MONITOR } } :: { any } do
    local panel: panels.Panel, name: string = case[1], case[2]
    local usual = panel.width
    for _, factor in { 1.5, 0.8, 2 } do
      panel:setSize(usual * factor)
      settle(env)
      local bar = surfaceOf(env, name)
      expect.near(assert(bar.height), theme.sizes.header * factor, 1e-6, `the bar at {factor}`)
      expect.near(assert(bar.width), panel.width, 1e-6, 'as wide as the panel')
      local outline = outlined(env, panel)
      expect.near(outline.headerHeight, theme.sizes.header * factor, 1e-9, 'the outline goes around the bar')
      expect.near(outline.headerRadius, theme.radii.panel * factor, 1e-9, 'with its corners')
      expect.near(outline.borderThickness, theme.sizes.headerRule * factor, 1e-9, 'and its line')
      local _, middle = assert(bar.pose):getPosition()
      local _, centre = panel.pose:getPosition()
      expect.near(middle + assert(bar.height) / 2, centre - panel.height / 2, 1e-5, 'the bar meets the bottom edge')
    end
  end
  expect.near(barOf(env, WINDOW):size(), layout, 1e-5, 'the bar has the layout that it had, so its text grew with it')
  env.running:close()
end)

test('a scaled bar takes a click where it draws its controls', function()
  local env = boot()
  env.window:setSize(env.window.width * 2)
  settle(env)
  local close = assert(env.host:find(`{WINDOW}:header/band/close/face`))
  env.running:click(fixture.nodeGeometry(close), 0.5, 0.5)
  expect.equal(env.closeRequests, 1, 'the close control answers')
  env.running:close()
end)

test('a resize leaves the size of the bar, at the usual density and at a scaled one', function()
  local env = boot()
  local header = env.host:theme().sizes.header
  for _, factor in { 1, 1.5 } do
    env.window:setSize(env.source.width / 750 * factor)
    settle(env)
    local before = env.window.width
    local request = assert(env.window.setContentSize)
    -- Taller than a new window opens, whose limit does not hold a resize.
    request(env.window, env.source.width * 1.2, 1400)
    settle(env)
    expect.near(height(env, WINDOW), header * factor, 1e-6, 'while the client has not answered')
    env.source:answer(env.source.width * 1.2, 1400)
    settle(env)
    expect.near(env.window.width, before * 1.2, 1e-6, 'the panel grows with its pixels')
    expect.near(height(env, WINDOW), header * factor, 1e-6, 'and the bar stays')
    expect.near(assert(surfaceOf(env, WINDOW).width), env.window.width, 1e-6, 'as wide as the panel')
  end
  env.running:close()
end)

test('a bar beneath a bent panel scales with its gap and follows the bend', function()
  local env = boot()
  local theme = env.host:theme()
  env.window:setCurve(0.4, 0, true)
  env.window:setSize(env.window.width * 2)
  settle(env)
  local bar = surfaceOf(env, WINDOW)
  expect.falsy(outlined(env, env.window).joined, 'the outline does not join a bent panel')
  expect.near(assert(bar.curve), 0.4, 1e-9, 'the bar bends about the radius of the panel')
  local _, middle = assert(bar.pose):getPosition()
  local _, centre = env.window.pose:getPosition()
  local gap = centre - env.window.height / 2 - (middle + assert(bar.height) / 2)
  expect.near(gap, theme.spacing.sm * 2, 1e-5, 'the gap scales too')
  env.running:close()
end)

test('the bar of a very small or very large panel stays at a size that can be read and used', function()
  local env = boot()
  local theme = env.host:theme()
  local usual = env.window.width
  env.window:setSize(usual / 20)
  settle(env)
  local least = theme.type.caption.size / theme.type.heading.size
  expect.near(height(env, WINDOW), theme.sizes.header * least, 1e-6, 'its title is as large as a caption')
  env.window:setSize(usual * 20)
  settle(env)
  expect.near(height(env, WINDOW), theme.sizes.header * band.LARGEST, 1e-6, 'and it stops growing')
  expect.near(assert(surfaceOf(env, WINDOW).width), env.window.width, 1e-5, 'but stays as wide as the panel')
  env.running:close()
end)

return test
