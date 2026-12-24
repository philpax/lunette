-- Measures how alignment snapping feels among several panels: how often it alters a placement made without regard to
-- them, and whether a slow drag past them moves evenly. The bounds are generous; they catch a snap that captures panels
-- from across the room or that jumps, not a change of tuning.
local testing = require '@testing'
local panelDesk = require '@testing/panel-desk'
local facing = require '@lunette-plugins/manipulation/facing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

-- A pose that faces the head from a random place in the space around a standing user.
local function placed(random: RandomGenerator): Mat4
  local distance, yaw = 1.1 + 1.1 * random:random(), math.rad(150 * random:random() - 75)
  return panelDesk.facing(
    vector.create(math.sin(yaw) * distance, 0.9 + 1.2 * random:random(), -math.cos(yaw) * distance)
  )
end

test('snapping leaves most placements among eight panels as the hand makes them', function()
  local random = lovr.math.newRandomGenerator(20261222)
  local altered, total = 0, 0
  for _ = 1, 6 do
    local f = fixture()
    f.native.events.headPose:set(lovr.math.newMat4():translate(panelDesk.HEAD))
    for index = 1, 8 do
      local panel = f:panel('panel ' .. index, 0, 0, 0)
      panel.pose:set(placed(random))
      panel.width, panel.height = 0.5 + 0.6 * random:random(), 0.35 + 0.35 * random:random()
    end
    local moved = f:panel('moved', 0, 1.5, -1.6)
    moved.width, moved.height = 0.8, 0.5
    local control = f:begin(moved, f:pointer 'controller')
    for _ = 1, 60 do
      local wanted = placed(random)
      control:propose { pose = wanted }
      local shift = vector.magnitude(facing.position(moved.pose) - facing.position(wanted))
      if shift > 1e-3 or panelDesk.turn(wanted, moved.pose) > 0.1 then
        altered += 1
      end
      total += 1
    end
    control:commit()
    f:close()
  end
  expect.truthy(altered / total < 0.35, `snapping altered {altered} of {total} placements`)
  expect.truthy(altered > 0, 'and it still snaps some')
end)

-- Drags a panel at arm's length past ten others over twenty seconds, and answers its pose each frame.
local function drag(entries: { string }): { Mat4 }
  local desk = panelDesk.boot(entries)
  for index = 1, 10 do
    local yaw, height = math.rad(-70 + 140 * (index - 1) / 9), if index % 2 == 0 then 1.78 else 1.22
    desk:window(panelDesk.facing(vector.create(math.sin(yaw) * 1.8, height, -math.cos(yaw) * 1.8)), 0.4, 0.3)
  end
  local function along(yaw: number): vector
    return vector.create(math.sin(yaw) * 1.5, 1.5 + 0.12 * math.sin(yaw * 5), -math.cos(yaw) * 1.5)
  end
  local held = desk:window(panelDesk.facing(along(math.rad(-60))), 0.5, 0.35)
  desk:grab(held)
  local poses: { Mat4 } = {}
  for frame = 1, 1440 do
    desk:pointAt(along(math.rad(-60 + 120 * frame / 1440)))
    desk:run()
    poses[frame] = lovr.math.newMat4(held.pose)
  end
  desk:close()
  return poses
end

test('a slow drag past ten panels moves evenly', function()
  local free, snapped = drag {}, drag { 'desktop/snapping' }
  local jump, turn, pulled = 0, 0, 0
  for frame = 2, #free do
    local hand = facing.position(free[frame]) - facing.position(free[frame - 1])
    local panel = facing.position(snapped[frame]) - facing.position(snapped[frame - 1])
    jump = math.max(jump, vector.magnitude(panel - hand))
    turn = math.max(turn, panelDesk.turn(snapped[frame - 1], snapped[frame]))
    pulled = math.max(pulled, vector.magnitude(facing.position(snapped[frame]) - facing.position(free[frame])))
  end
  expect.truthy(pulled > 2e-3, 'the drag passes through snaps')
  -- The hand moves the panel about two millimetres a frame.
  expect.truthy(jump < 4e-3, `no frame jumps, but one moved the panel {jump * 1000} millimetres more than the hand`)
  expect.truthy(turn < 0.5, `nor turns it at once, but one turned it {turn} degrees`)
end)

return test
