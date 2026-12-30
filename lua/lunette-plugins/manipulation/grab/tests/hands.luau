-- Covers tracked hands: a pinch on a titlebar grabs, a hand's grip grabs nothing, because the grasp of a grab sphere is
-- a separate interactor, a pinch beyond reach moves the panel's depth with the hand's distance from the head in the manner of HOMER, from the pose
-- that the hold follows, while one within reach does not, two pinching hands scale the panel and turn it about the
-- workspace frame's up, also when they start one above the other, and a bare hand grabs through the laser.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local laser = require '@lunette-contracts/laser'
local vrUi = require '@testing/vr-ui'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local function titlebar(f: fixture.Fixture, distance: number?): fixture.Surface
  local surface = f:surface 'titlebar'
  function surface:triggerGrabs(): boolean
    return true
  end
  if distance then
    function surface:raycast(origin: vector): (number?, number?, number?)
      return origin.x + 0.5, 0.5 - origin.y, distance
    end
  end
  return surface
end

local function at(x: number, y: number, z: number): Mat4
  return lovr.math.newMat4():translate(x, y, z)
end

test("a pinch on a titlebar grabs, and a hand's grip grabs nothing", function()
  local f = fixture()
  local hand = f:pointer 'hand'
  local panel = titlebar(f)
  f:update(hand, { panel }, { grip = true })
  expect.equal(hand.session, nil, 'the grip grabs nothing')
  f:update(hand, { panel }, {})
  f:update(hand, { panel }, { buttons = { left = true } })
  expect.equal(hand.session and hand.session.target.surface, panel, 'a pinch on the titlebar grabs')
  f:update(hand, { panel }, {})
  expect.equal(#f.drops, 1, 'the pinch released commits')
  f:close()
end)

test("a pinch beyond reach moves the panel's depth with the hand's distance from the head", function()
  local f = fixture()
  local hand = f:pointer 'hand'
  local panel = titlebar(f)
  local start = at(0.2, -0.3, -0.3)
  f:update(hand, { panel }, { x = 0.2, y = -0.3, buttons = { left = true }, pose = start })
  expect.truthy(hand.session, 'the pinch grabs')
  -- The hand moves a tenth farther from the head, so the panel does too, from its far greater distance.
  f:update(hand, { panel }, { x = 0.2, y = -0.3, buttons = { left = true }, pose = at(0.22, -0.33, -0.33) })
  expect.near(vector.magnitude(facing.position(panel.pose)), 2.2, 1e-4, 'the panel keeps the ratio of distances')
  f:update(hand, { panel }, {})
  f:close()
end)

test('a pinch within reach carries the panel with the hand alone', function()
  local f = fixture()
  local hand = f:pointer 'hand'
  local panel = titlebar(f, 0.3)
  f:update(hand, { panel }, { x = 0.2, y = -0.3, buttons = { left = true }, pose = at(0.2, -0.3, -0.3) })
  f:update(hand, { panel }, { x = 0.2, y = -0.3, buttons = { left = true }, pose = at(0.22, -0.33, -0.33) })
  local position = facing.position(panel.pose)
  expect.near(vector.magnitude(position - vector.pack(0.02, -0.03, -2.03)), 0, 1e-4, 'the panel moves as the hand')
  f:update(hand, { panel }, {})
  f:close()
end)

test("two pinching hands scale the panel and turn it about the frame's up by the line between them", function()
  local f = fixture()
  local first, second = f:pointer 'hand', f:pointer 'hand'
  local panel = titlebar(f)
  f:update(first, { panel }, { x = -0.2, buttons = { left = true }, pose = at(-0.2, 0, 0) })
  f:update(second, { panel }, { x = 0.2, buttons = { left = true }, pose = at(0.2, 0, 0) })
  expect.equal(second.session, first.session, 'the second hand joins')
  -- The second hand swings forward a quarter turn about the first, and moves apart to twice the separation.
  local swung = at(-0.2 + 0.8 * math.cos(math.pi / 4), 0, -0.8 * math.sin(math.pi / 4))
  f:update(second, { panel }, { x = 0.2, buttons = { left = true }, pose = swung })
  expect.near(panel.width, 2, 1e-4, 'the panel scales by the change in separation')
  f:update(first, { panel }, { x = -0.2, buttons = { left = true }, pose = at(-0.2, 0, 0.001) })
  local fx, _, fz = panel.pose:mul(0, 0, 1, 0)
  local toward = assert(facing.toward(facing.position(panel.pose), vector.zero, vector.pack(0, 1, 0), panel.pose))
  local tx, _, tz = toward:mul(0, 0, 1, 0)
  -- The line turned counterclockwise seen from above, so the panel turned that way from facing.
  local turned = math.atan2(tz * fx - tx * fz, tx * fx + tz * fz)
  expect.near(turned, math.pi / 4, 1e-3, 'the panel turns with the line between the hands')
  f:update(first, { panel }, {})
  f:update(second, { panel }, {})
  f:close()
end)

test(
  'a pinch beyond reach takes the ratio of distances from the pose it follows, so the panel does not jump',
  function()
    local f = fixture()
    local hand = f:pointer 'hand'
    local panel = titlebar(f)
    -- The effective pose lies farther from the head than the direct pose, as the gain pipeline can leave it.
    local effective, direct = at(0.2, -0.3, -0.3), at(0.2, -0.3, -0.15)
    f:update(hand, { panel }, { x = 0.2, y = -0.3, buttons = { left = true }, pose = effective, directPose = direct })
    expect.truthy(hand.session, 'the pinch grabs')
    -- The hand swings across the view at the same distance from the head.
    local swung = lovr.math.newMat4():rotate(0.05, 0, 1, 0):mul(effective)
    f:update(hand, { panel }, { x = 0.2, y = -0.3, buttons = { left = true }, pose = swung, directPose = direct })
    expect.near(vector.magnitude(facing.position(panel.pose)), 2, 1e-4, 'the panel keeps its distance from the head')
    f:update(hand, { panel }, {})
    f:close()
  end
)

test('two pinching hands that start one above the other turn the panel once their line leaves the up', function()
  local f = fixture()
  local first, second = f:pointer 'hand', f:pointer 'hand'
  local panel = titlebar(f)
  f:update(first, { panel }, { y = -0.2, buttons = { left = true }, pose = at(0, -0.2, 0) })
  f:update(second, { panel }, { y = 0.2, buttons = { left = true }, pose = at(0, 0.2, 0) })
  expect.equal(second.session, first.session, 'the second hand joins with their line along the up')
  f:update(second, { panel }, { y = 0.2, buttons = { left = true }, pose = at(0.4, -0.2, 0) })
  local swung = at(0.4 * math.cos(math.pi / 4), -0.2, -0.4 * math.sin(math.pi / 4))
  f:update(second, { panel }, { y = 0.2, buttons = { left = true }, pose = swung })
  f:update(first, { panel }, { y = -0.2, buttons = { left = true }, pose = at(0, -0.2, 0.001) })
  local fx, _, fz = panel.pose:mul(0, 0, 1, 0)
  local toward = assert(facing.toward(facing.position(panel.pose), vector.zero, vector.pack(0, 1, 0), panel.pose))
  local tx, _, tz = toward:mul(0, 0, 1, 0)
  local turned = math.atan2(tz * fx - tx * fz, tx * fx + tz * fz)
  expect.near(turned, math.pi / 4, 1e-3, 'the turn starts from the first line that leaves the up')
  f:update(first, { panel }, {})
  f:update(second, { panel }, {})
  f:close()
end)

test('a tracked bare hand grabs a titlebar by pinching through the laser', function()
  local f = fixture { entries = { 'theme', 'laser' } }
  local controls = vrUi.hands(f.native)
  local beams = f.session:observe(laser.capability)
  local service = assert(beams.service)
  service:attach(assert(beams.context))
  local panel = titlebar(f)
  controls:pose('left', lovr.math.newMat4():translate(0.2, -0.3, 0))
  f.native.events.controllers.left.skeleton = {}
  service:update { panel }
  local hand = assert(service:pointer 'left')
  expect.equal(hand.kind, 'hand', 'the bare hand points with a hand pointer')
  controls:button('left', 'trigger', true)
  service:update { panel }
  local grab = assert(hand.session, 'the pinch on the titlebar grabs')
  expect.equal(grab.kind, 'hand', 'as a hand')
  expect.equal(grab.target.surface, panel, 'the titlebar')
  controls:button('left', 'trigger', false)
  service:update { panel }
  expect.falsy(grab.live, 'opening the pinch commits')
  expect.equal(#f.drops, 1, 'with a drop')
  f:close()
end)

return test
