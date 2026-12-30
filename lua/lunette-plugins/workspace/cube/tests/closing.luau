-- Covers how the switcher closes without a change, and that every way out, a failure and the plugin's end included, leaves
-- no key, pointer, or fingertip held.
local testing = require '@testing'
local menu = require '@lunette-contracts/menu'
local uiHost = require '@lunette-contracts/ui-host'
local workspaceFrame = require '@lunette-contracts/workspace-frame'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local function unchanged(env: fixture.Fixture, how: string): ()
  expect.equal(env:status(), nil, how .. ' closes the switcher')
  expect.equal(env.ws:active().name, 'Main', how .. ' changes no workspace')
  expect.equal(#env.ws:list(), 2, how .. ' creates none')
  expect.falsy(env:captured(), how .. ' leaves no session')
  table.clear(env.delivered)
  env:press { 'a' }
  expect.equal(table.concat(env.delivered, ','), 'a', how .. ' returns the keys')
end

test('Escape, the chord, and a press elsewhere close it', function(): ()
  local env = fixture.new()
  env:toggle()
  env:press { 'right' }
  env:press { 'escape' }
  unchanged(env, 'Escape')
  env:toggle()
  env:press { 'right' }
  env:toggle()
  unchanged(env, 'the chord')
  local mouse = env:mouse()
  env:toggle()
  env:point(mouse, vector.pack(3, 1.5, -0.5), false)
  env:point(mouse, vector.pack(3, 1.5, -0.5), true)
  env:point(mouse, vector.pack(3, 1.5, -0.5), false)
  unchanged(env, 'a press elsewhere')
  env:close()
end)

test('a press elsewhere does not reach the window under it, and hovering one takes no input there', function(): ()
  local env = fixture.new()
  local mouse = env:mouse()
  env:window(1, lovr.math.newMat4():translate(0.9, 1.5, -0.6):rotate(-1, 0, 1, 0))
  local at = vector.pack(0.9, 1.5, -0.6)
  env:toggle()
  table.clear(env.native.events.input)
  env:point(mouse, at, false)
  env:point(mouse, at, true)
  env:point(mouse, at, false)
  unchanged(env, 'a press over a window')
  for _, call in env.native.events.input do
    expect.truthy(call[1] ~= 'button' and call[1] ~= 'scroll', 'the window receives no part of the press')
  end
  env:close()
end)

test('Escape during a drag returns the mouse', function(): ()
  local env = fixture.new()
  local mouse = env:mouse()
  env:toggle()
  local start = env:tile(vector.pack(0, 0, 0))
  env:point(mouse, start, false)
  env:point(mouse, start, true)
  env:point(mouse, start + vector.pack(fixture.PITCH, 0, 0), true)
  expect.equal(env:status(), 'Switch to Web', 'the drag moved the cursor')
  expect.truthy(mouse.session, 'the mouse drives the drag')
  env:press { 'escape' }
  expect.equal(mouse.session, nil, 'the mouse is free')
  env:point(mouse, start, false)
  unchanged(env, 'Escape during a drag')
  env:close()
end)

test('a press elsewhere with the other hand cancels a drag', function(): ()
  local env = fixture.new()
  env:toggle()
  env:aim(env:tile(vector.pack(0, 0, 0)))
  env.controls:button('right', 'trigger', true)
  env:run()
  env:aim(env:tile(vector.pack(1, 0, 0)))
  expect.equal(env:status(), 'Switch to Web', 'the right hand drags the cursor')
  env.controls:pose('left', lovr.math.newMat4():translate(-0.2, 1.4, 0):rotate(math.pi / 2, 0, 1, 0))
  env.controls:tracked('left', true)
  env:run(20)
  env.controls:button('left', 'trigger', true)
  env:run()
  env.controls:button('left', 'trigger', false)
  env.controls:button('right', 'trigger', false)
  env:run(2)
  unchanged(env, 'the other hand')
  env:close()
end)

test('panels behind it take no fingertip until it closes, and essential ones keep theirs', function(): ()
  local env = fixture.new { entries = { 'ui-host' } }
  local service = assert(env.interaction.service)
  local observed = env.session:observe(uiHost.capability)
  local host, owner = assert(observed.service), assert(observed.context)
  local function panel(name: string, essential: boolean): any
    local made = host:newPanel(owner, {
      name = name,
      essential = essential,
      width = 0.2,
      height = 0.2,
      pose = lovr.math.newMat4():translate(0, 1.4, -0.7),
    })
    return assert(made:surface())
  end
  local plain, essential = panel('plain', false), panel('essential', true)
  local popup: any = { dead = false, above = essential }
  local window: any = env:window(1)
  env:toggle()
  expect.truthy(service:pointingSuppressed(plain) and service:pointingSuppressed(window), 'both panels are withheld')
  expect.falsy(service:pointingSuppressed(essential), 'an essential panel, such as the wrist menu, is not')
  expect.falsy(service:pointingSuppressed(popup), 'nor is what it opens')
  env:toggle()
  expect.falsy(service:pointingSuppressed(plain) or service:pointingSuppressed(window), 'closing ends it')
  env:close()
end)

test('the end of host input capture closes it', function(): ()
  local env = fixture.new()
  env:toggle()
  env.native.changeCapture({ change = 'ended', state = 'inactive', reason = 'chord' } :: any)
  env:run()
  unchanged(env, 'the end of capture')
  env:close()
end)

test('a failure while it draws reports once and closes it', function(): ()
  local env = fixture.new()
  env:window(1)
  env:toggle()
  local graphics: any = lovr.graphics
  local font = graphics.getDefaultFont
  graphics.getDefaultFont = function(): never
    error('no font', 0)
  end
  env.controls:draw()
  graphics.getDefaultFont = font
  local reported = env.native.events.reported
  expect.equal(#reported, 1, 'the failure is reported')
  expect.truthy(string.find(reported[1].message, 'no font', 1, true), 'with its cause')
  unchanged(env, 'a failure')
  table.clear(reported)
  testing.takeReports()
  env:close()
end)

test('stopping the plugin during a drag releases everything', function(): ()
  local env = fixture.new()
  local mouse = env:mouse()
  env:toggle()
  local start = env:tile(vector.pack(0, 0, 0))
  env:point(mouse, start, false)
  env:point(mouse, start, true)
  env.session.instances['desktop/workspace-cube']:disable()
  expect.equal(mouse.session, nil, 'the mouse is free')
  env:point(mouse, start, false)
  unchanged(env, 'stopping the plugin')
  env:close()
end)

test('the menu action opens and closes it and shows which', function(): ()
  local env = fixture.new()
  local menus = assert(env.session:observe(menu.capability).service)
  local function row(): menu.Descriptor
    for _, action in menus:list() do
      if action.id == 'desktop/workspace-cube' then
        return action
      end
    end
    error 'the action is missing'
  end
  expect.falsy(row().selected, 'the action starts unmarked')
  expect.equal(menus:invoke('desktop/workspace-cube').kind, 'invoked')
  env:run()
  expect.equal(env:status(), 'Stay in Main', 'the action opens the switcher')
  expect.truthy(row().selected, 'and is marked')
  menus:invoke 'desktop/workspace-cube'
  env:run()
  unchanged(env, 'the action')
  expect.falsy(row().selected, 'and its mark ends')
  env:close()
end)

test('a recenter closes it', function(): ()
  local env = fixture.new { entries = { 'workspace-frame' } }
  env:toggle()
  local frames = assert(env.session:observe(workspaceFrame.capability).service)
  local before = frames:current()
  env.controls:pose('head', lovr.math.newMat4():translate(1, 1.5, 0))
  local menus = assert(env.session:observe(menu.capability).service)
  menus:invoke 'workspace-frame/recenter'
  env:run()
  expect.truthy(before ~= frames:current(), 'the frame moved')
  unchanged(env, 'a recenter')
  env:close()
end)

return test
