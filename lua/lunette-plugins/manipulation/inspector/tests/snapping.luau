-- Covers the exactness of the Transform section's edits: with alignment snapping running, an entered height or turn
-- that a motion proposal would snap to another panel's height or to level stays as entered, and so does a dial's
-- preview.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

test('alignment snapping leaves entries and previews exact, where it would snap a motion to the same place', function()
  local env = fixture.new { entries = { 'desktop/snapping' } }
  local neighbour = env.native.newWindow(8)
  neighbour.width, neighbour.height = 800, 600
  env.registry:fromWindow(env.owner, neighbour, {
    pose = lovr.math.newMat4():translate(-0.86, 1.4, -1.2),
    width = 0.8,
  })
  env.running:step()
  env:open()
  local target = assert(env.service:targetFor(env.window :: any))

  -- Beside the neighbour, within the hold of its height and of level, and out of reach of its edges.
  local probe = assert(env.service:begin(env.interactionOwner, { target = target }))
  local snapped =
    probe:propose({ pose = lovr.math.newMat4():translate(0, 1.404, -1.2):rotate(math.rad(0.4), 0, 0, 1) }, 'motion')
  probe:cancel 'user'
  local pose = assert(snapped.pose)
  expect.near(facing.position(pose).y, 1.4, 1e-5, "a motion snaps to the neighbour's height")
  expect.near(select(3, facing.angles(facing.orientation(pose))), 0, 1e-4, 'and to level')

  env:enter('y', '1.404')
  expect.near(facing.position(env.window.pose).y, 1.404, 1e-6, 'an entry keeps the height it gives')
  expect.equal(env:shown 'y', '1.404', 'and shows it')
  env:enter('roll', '0.4')
  local _, _, roll = facing.angles(facing.orientation(env.window.pose))
  expect.near(math.deg(roll), 0.4, 1e-3, 'an entered turn within the level snap stays as entered')
  local dial = assert(env:node 'orientation/dials/roll')
  dial.props.onChange(-5)
  env.running:step()
  dial.props.onChange(0.4)
  env.running:step()
  _, _, roll = facing.angles(facing.orientation(env.window.pose))
  expect.near(math.deg(roll), 0.4, 1e-3, 'a preview stays as the dial gives it')
  assert(env:node 'orientation/dials/roll').props.onCommit(0.4)
  env.running:step()
  _, _, roll = facing.angles(facing.orientation(env.window.pose))
  expect.near(math.deg(roll), 0.4, 1e-3, 'and so does its commit')
  env:close()
end)

return test
