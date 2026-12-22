-- Covers the double-tap that cancels a grab, from the controller's upper face button to the panel's return: only a hand
-- that holds the panel cancels, a button held since before the grab, tapped once, or held for increment snapping does not,
-- and on the left hand the double-tap does not also hide the panels.
local testing = require '@testing'
local panelDesk = require '@testing/panel-desk'
local menu = require '@lunette-contracts/menu'
local facing = require '@lunette-plugins/manipulation/facing'
local expect = testing.expect
local test = testing.suite()

local AHEAD = vector.create(0.2, 1.2, -1.9)

local function tap(desk: panelDesk.Desk, hand: 'left' | 'right', button: string): ()
  desk.controls:button(hand, button, true)
  desk:run(4)
  desk.controls:button(hand, button, false)
  desk:run(4)
end

local function carried(entries: { string }?): (panelDesk.Desk, any, Mat4)
  local desk = panelDesk.boot(entries)
  local panel = desk:window(panelDesk.facing(AHEAD))
  local start = lovr.math.newMat4(panel.pose)
  desk:grab(panel)
  desk:aim(0.5, 0.1)
  desk:run(10)
  expect.truthy(vector.magnitude(facing.position(panel.pose) - AHEAD) > 0.3, 'the grab carries the panel')
  return desk, panel, start
end

local function returned(panel: any, start: Mat4): ()
  local wanted = { start:unpack(true) }
  for index, value in { panel.pose:unpack(true) } do
    expect.near(value, wanted[index], 1e-5, `element {index} of the returned pose`)
  end
end

test('a double-tap of the holding hand returns the panel, and the held grip does not grab it again', function()
  local desk, panel, start = carried { 'desktop/snapping' }
  tap(desk, 'right', 'b')
  expect.truthy(desk:held(panel), 'one tap leaves the grab')
  tap(desk, 'right', 'b')
  expect.falsy(desk:held(panel), 'the second ends it')
  returned(panel, start)
  desk:aim(-0.2, 0)
  desk:run(10)
  returned(panel, start)
  desk:close()
end)

test("the other hand's button, slow taps, and a button held since before the grab do not cancel", function()
  local desk, panel = carried()
  desk.controls:tracked('left', true)
  tap(desk, 'left', 'y')
  tap(desk, 'left', 'y')
  expect.truthy(desk:held(panel), "the other hand's double-tap leaves the grab")
  tap(desk, 'right', 'b')
  desk:run(40)
  tap(desk, 'right', 'b')
  expect.truthy(desk:held(panel), 'two taps more than half a second apart are no pair')
  desk:close()

  local again = panelDesk.boot()
  local other = again:window(panelDesk.facing(AHEAD))
  again.controls:button('right', 'b', true)
  again:grab(other)
  again.controls:button('right', 'b', false)
  again:run(4)
  tap(again, 'right', 'b')
  expect.truthy(again:held(other), 'the press held into the grab is not its first tap')
  again:close()
end)

test('a hold for increment snapping is no tap, before or after a quick press', function()
  local desk, panel = carried { 'desktop/snapping' }
  local function press(down: number, up: number): ()
    desk.controls:button('right', 'b', true)
    desk:run(down)
    desk.controls:button('right', 'b', false)
    desk:run(up)
  end
  -- 72 frames are a second.
  press(20, 4)
  press(5, 4)
  expect.truthy(desk:held(panel), 'a hold of 0.28 seconds and then a tap')
  desk:run(40)
  press(10, 4)
  press(30, 4)
  expect.truthy(desk:held(panel), 'a tap of 0.14 seconds and then a hold')
  desk:run(40)
  press(5, 4)
  press(5, 1)
  expect.falsy(desk:held(panel), 'two taps still cancel')
  desk:close()
end)

test('a double-tap of the left hand that holds a panel cancels the grab and leaves the panels shown', function()
  local desk = panelDesk.boot { 'menu', 'desktop/actions', 'desktop/snapping' }
  local panel = desk:window(panelDesk.facing(AHEAD))
  local start = lovr.math.newMat4(panel.pose)
  desk:aim(1.5, 0)
  desk.controls:tracked('left', true)
  desk.controls:pose('left', lovr.math.newMat4():translate(0.2, 1.2, 0))
  desk:run(10)
  desk.controls:button('left', 'grip', true)
  desk:run()
  expect.truthy(desk:held(panel), 'the left hand grabs')
  desk.controls:pose('left', lovr.math.newMat4():translate(0.2, 1.2, 0):rotate(0.4, 0, 1, 0))
  desk:run(10)
  tap(desk, 'left', 'y')
  tap(desk, 'left', 'y')
  expect.falsy(desk:held(panel), 'the double-tap cancels')
  returned(panel, start)
  local actions = assert(desk.session:observe(menu.capability).service)
  for _, descriptor in actions:list() do
    if descriptor.id == 'desktop/panels/hide' then
      expect.falsy(descriptor.selected, 'the panels stay shown')
    end
  end
  desk:close()
end)

return test
