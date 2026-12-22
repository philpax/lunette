-- Covers the thumbstick during a grab, from the headset's axes to where the panel ends up: a push drives one axis until
-- the stick recentres, the output starts from zero at the dead zone's edge, and the precision modifier slows it.
local testing = require '@testing'
local panelDesk = require '@testing/panel-desk'
local facing = require '@lunette-plugins/manipulation/facing'
local expect = testing.expect
local test = testing.suite()

local AHEAD = vector.create(0.2, 1.2, -1.9)

-- The panel's yaw away from facing the head, in degrees.
local function yaw(pose: Mat4): number
  local toward = panelDesk.facing(facing.position(pose))
  local angle = facing.angles(facing.offset(facing.orientation(toward), facing.orientation(pose)))
  return math.deg(angle)
end

local function depth(desk: panelDesk.Desk, pose: Mat4): number
  return vector.magnitude(facing.position(pose) - desk.hand)
end

local function grabbed(entries: { string }?): (panelDesk.Desk, any)
  local desk = panelDesk.boot(entries)
  local panel = desk:window(panelDesk.facing(AHEAD))
  desk:grab(panel)
  return desk, panel
end

test('a depth push that strays off its axis does not turn the panel until the stick recentres', function()
  local desk, panel = grabbed()
  local tilt = math.rad(12)
  desk.controls:axis('right', math.sin(tilt), math.cos(tilt))
  desk:run(20)
  expect.near(yaw(panel.pose), 0, 0.05, 'the stray deflection turns nothing')
  local pushed = depth(desk, panel.pose)
  expect.truthy(pushed > 1.8, 'and the push moves the panel away')
  -- The stick rolls round to the side without recentring, so it still drives the depth axis, which is now idle.
  desk.controls:axis('right', 1, 0)
  desk:run(20)
  expect.near(yaw(panel.pose), 0, 0.05, 'the axis stays locked')
  expect.near(depth(desk, panel.pose), pushed, 1e-3, 'and an idle depth axis holds the panel')
  desk.controls:axis('right', 0, 0)
  desk:run()
  desk.controls:axis('right', 1, 0.3)
  desk:run(20)
  expect.truthy(math.abs(yaw(panel.pose)) > 10, 'after the stick recentres the yaw axis turns the panel')
  expect.near(depth(desk, panel.pose), pushed, 1e-3, 'at the same depth')
  desk:close()
end)

-- How far a tenth of a second of depth deflection moves the panel, in millimetres.
local function tap(deflection: number, precise: boolean): number
  local desk, panel = grabbed()
  local before = depth(desk, panel.pose)
  desk.controls:button('right', 'a', precise)
  desk.controls:axis('right', 0, deflection)
  desk:run(7)
  desk.controls:axis('right', 0, 0)
  desk:run()
  local moved = (depth(desk, panel.pose) - before) * 1000
  desk:close()
  return moved
end

test('a push starts from zero at the edge of the dead zone, and the precision modifier slows it', function()
  expect.near(tap(0.19, false), 0, 0.1, 'a push within the dead zone moves nothing')
  local least = tap(0.21, false)
  expect.truthy(least > 0.5 and least < 5, `a push just past it moves a few millimetres, not {least}`)
  local full, slow = tap(1, false), tap(1, true)
  expect.near(slow / full, 0.25, 0.03, 'the modifier slows the thumbstick to the precision fraction')
end)

return test
