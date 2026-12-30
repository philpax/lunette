-- Covers how closely plain pointing follows the controller, from the headset's input to the drawn beam and the press that
-- a window receives: speed-based gain applies only during a session, and an offset that the precision modifier or a
-- session leaves eases away.
local testing = require '@testing'
local panelDesk = require '@testing/panel-desk'
local expect = testing.expect
local test = testing.suite()

-- The filter's lag bound, in degrees, with room for single-precision drift.
local LAG = 0.3

-- Turns the controller by an angle in degrees over some seconds at a steady rate, and answers how far the beam then is
-- from it.
local function sweep(desk: panelDesk.Desk, degrees: number, seconds: number): number
  local frames = math.floor(seconds / panelDesk.FRAME + 0.5)
  desk:aim(math.rad(-degrees / 2), 0)
  desk:run(30)
  for frame = 1, frames do
    desk:aim(math.rad(degrees * (frame / frames - 0.5)), 0)
    desk:run()
  end
  return panelDesk.angle(desk:beam(), desk:controller())
end

test('the beam stays with the controller through slow and long turns', function()
  local desk = panelDesk.boot()
  expect.truthy(sweep(desk, 60, 4) < LAG, 'after a slow sweep across the room')
  expect.truthy(sweep(desk, 10, 1) < LAG, 'after a short turn')
  desk:close()
end)

test('a click after a slow turn lands on the window point that the controller aims at', function()
  local desk = panelDesk.boot()
  desk.hand = panelDesk.HEAD
  local panel = desk:window(panelDesk.facing(vector.create(0, 1.5, -2)), 2, 1)
  desk:aim(math.rad(-20), 0)
  desk:run(30)
  -- Twelve degrees a second is well below the speed at which gain is full.
  for frame = 1, 144 do
    desk:aim(math.rad(-20 + 24 * frame / 144), 0)
    desk:run()
  end
  desk:run(30)
  desk.controls:button('right', 'trigger', true)
  desk:run()
  desk.controls:button('right', 'trigger', false)
  desk:run()
  local x: number? = nil
  for _, call in desk.native.events.input do
    if call[1] == 'pointer' or call[1] == 'motion' or call[1] == 'enter' then
      x = (call :: any)[2] :: number
    end
  end
  -- Four degrees right of centre at two metres, on a window a thousand pixels a metre.
  expect.near(
    assert(x, 'the window receives the pointer'),
    1000 + 2000 * math.tan(math.rad(4)),
    12,
    'the clicked pixel'
  )
  expect.truthy(#desk.controls:nativeCalls 'button' >= 2, 'the window receives the press and the release')
  expect.falsy(panel.dead)
  desk:close()
end)

test('the offset that the precision modifier leaves eases away over a quarter of a second', function()
  local desk = panelDesk.boot()
  desk:aim(0, 0)
  desk:run(30)
  desk.controls:button('left', 'x', true)
  for frame = 1, 36 do
    desk:aim(math.rad(20) * frame / 36, 0)
    desk:run()
  end
  local before = panelDesk.angle(desk:beam(), desk:controller())
  expect.near(before, 15, 0.5, 'the modifier slows the beam to a quarter')
  desk:run(10)
  expect.near(panelDesk.angle(desk:beam(), desk:controller()), before, 0.1, 'and holds the offset while it is held')
  desk.controls:button('left', 'x', false)
  local largest, last = 0, before
  for _ = 1, 9 do
    desk:run()
    local now = panelDesk.angle(desk:beam(), desk:controller())
    expect.truthy(now <= last + 1e-3, 'the offset only shrinks')
    largest = math.max(largest, last - now)
    last = now
  end
  expect.truthy(last > 1, 'half way through the offset is still easing')
  expect.truthy(largest < 2, `no frame jumps the beam, but one moved it {largest} degrees`)
  desk:run(10)
  expect.truthy(panelDesk.angle(desk:beam(), desk:controller()) < LAG, 'and then it is gone')
  desk:close()
end)

test('gain applies during a grab, and the offset it leaves eases away once the grab ends', function()
  local desk = panelDesk.boot()
  local panel = desk:window(panelDesk.facing(vector.create(0.2, 1.2, -2)))
  desk:grab(panel)
  for frame = 1, 72 do
    desk:aim(math.rad(5) * frame / 72, 0)
    desk:run()
  end
  local offset = panelDesk.angle(desk:beam(), desk:controller())
  expect.truthy(offset > 1, 'slow motion moves the held panel less than the hand')
  desk.controls:button('right', 'grip', false)
  desk:run(2)
  local released = panelDesk.angle(desk:beam(), desk:controller())
  expect.truthy(released > offset / 2, 'the release does not jump the beam')
  desk:run(20)
  expect.truthy(panelDesk.angle(desk:beam(), desk:controller()) < LAG, 'and the beam returns to the controller')
  desk:close()
end)

return test
