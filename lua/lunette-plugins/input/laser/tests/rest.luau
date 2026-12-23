-- Covers the ray of a controller that the user put down: what makes it stand down, and what brings it back.
local testing = require '@testing'
local panelDesk = require '@testing/panel-desk'
local rest = require '../private/rest'
local expect = testing.expect
local test = testing.suite()

local SECOND = math.floor(1 / panelDesk.FRAME)

local function boot(): panelDesk.Desk
  local desk = panelDesk.boot()
  desk:window(panelDesk.facing(vector.create(0, 1.5, -2)), 2, 1)
  desk:aim(0, 0)
  desk:run(5)
  return desk
end

-- Runs frames while the controller moves about where it is, by a distance in metres and an angle in radians.
local function shake(desk: panelDesk.Desk, seconds: number, distance: number, angle: number): ()
  local hand = desk.hand
  for frame = 1, math.floor(seconds * SECOND) do
    local swing = math.sin(frame * panelDesk.FRAME * 2 * math.pi)
    desk.hand = hand + vector.create(distance * swing, 0, 0)
    desk:aim(angle * swing, 0)
    desk:run()
  end
  desk.hand = hand
  desk:aim(0, 0)
  desk:run()
end

local function hovers(desk: panelDesk.Desk): boolean
  return assert(desk.lasers:pointer 'right').hovered ~= nil
end

local function drawn(desk: panelDesk.Desk): boolean
  return (pcall(desk.beam, desk))
end

-- Leaves the controller on a table, where only tracking noise moves it.
local function putDown(desk: panelDesk.Desk): ()
  shake(desk, 4, 0.0005, 0.002)
  expect.falsy(hovers(desk), 'the ray hovers nothing')
end

test('a controller that was put down points at nothing until it is picked up', function()
  local desk = boot()
  expect.truthy(hovers(desk) and drawn(desk), 'the ray works at first')
  local pulses = desk.native.events.haptics or 0
  putDown(desk)
  expect.falsy(drawn(desk), 'and is not drawn')
  expect.equal(desk.native.events.haptics or 0, pulses, 'and the controller does not buzz on the table')
  table.clear(desk.native.events.input)
  shake(desk, 1, 0.005, 0.02)
  expect.falsy(hovers(desk), 'a knock on the table does not wake it')
  expect.equal(#desk.controls:nativeCalls 'pointer', 0, 'and the window receives nothing')
  desk.hand += vector.create(0, 0.03, 0)
  desk:aim(0, 0)
  desk:run(2)
  expect.truthy(hovers(desk) and drawn(desk), 'picking it up brings the ray back')
  desk:close()
end)

test('a controller held as steadily as a hand can keeps its ray', function()
  local desk = boot()
  for _ = 1, 10 do
    shake(desk, 1, 0.004, 0.012)
    expect.truthy(hovers(desk), 'the ray stays on the window')
  end
  desk:close()
end)

test('a touched control wakes the ray, and a press lands where the controller points', function()
  local desk = boot()
  for _, control in { 'a', 'b', 'grip' } :: { DeviceButton } do
    putDown(desk)
    desk.controls:button('right', control, true)
    desk:run()
    expect.truthy(hovers(desk) or control == 'grip', `{control} wakes it`)
    desk.controls:button('right', control, false)
    desk:run()
    expect.truthy(hovers(desk), `and it stays awake after {control}`)
  end
  putDown(desk)
  desk.controls:axis('right', 0, 1)
  desk:run()
  expect.truthy(hovers(desk), 'the thumbstick wakes it')
  desk.controls:axis('right', 0, 0)
  putDown(desk)
  table.clear(desk.native.events.input)
  desk.controls:button('right', 'trigger', true)
  desk:run()
  desk.controls:button('right', 'trigger', false)
  desk:run()
  expect.truthy(#desk.controls:nativeCalls 'pointer' > 0, 'the window hears where the press is')
  expect.equal(#desk.controls:nativeCalls 'button', 2, 'and receives the press and the release')
  desk:close()
end)

test('tracking that comes and goes leaves a controller at rest, and a grab held still goes on', function()
  local desk = boot()
  putDown(desk)
  desk.controls:tracked('right', false)
  desk:run(SECOND)
  desk.controls:tracked('right', true)
  desk:run(2)
  expect.falsy(hovers(desk), 'a controller that nobody moved is still at rest')
  desk.hand += vector.create(0, 0.03, 0)
  local panel = desk:window(panelDesk.facing(vector.create(0, 1.5, -1.5)))
  desk:grab(panel)
  shake(desk, 5, 0.0005, 0.002)
  expect.truthy(desk:held(panel), 'the grab lasts as long as the grip')
  desk:close()
end)

test('a configuration can keep the ray of a still controller', function()
  local settings: rest.Settings =
    { enabled = false, after = 3, stillDistance = 1, stillAngle = 1, wakeDistance = 1, wakeAngle = 1 }
  local state = rest.new()
  local aim: rest.Aim = { origin = vector.zero, direction = vector.create(0, 0, -1) }
  for _ = 1, 100 do
    expect.falsy(rest.update(state, settings, aim, false, 0.1), 'it never rests')
  end
end)

return test
