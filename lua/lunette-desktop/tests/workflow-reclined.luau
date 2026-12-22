-- A user who lies down, on the shipped desktop: the wrist menu turns lying-down mode on and recenters, the panels follow the
-- head to the ceiling, and a controller moves one there and undoes it.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

test(
  'after a lying-down recenter, a panel overhead moves with a grab, stays upright for the user, and undoes',
  function()
    local f = physical.boot { captured = false }
    physical.act(f, 'workspace-frame/lying-down')
    physical.act(f, 'workspace-frame/recenter')
    -- The user looks from the wrist up to the ceiling while the recenter counts down.
    local head = lovr.math.newMat4():translate(0, 0.5, 0):rotate(math.rad(88), 1, 0, 0)
    f.controls:pose('head', head)
    physical.run(f, 72 * 4)
    local function overhead(): Mat4
      return lovr.math.newMat4(f.frames:current()):mul(f.panels.window.pose)
    end
    local start = physical.position(f, 'window')
    local eyes, above = vector.create(head:getPosition()), vector.create(overhead():getPosition())
    expect.near(vector.dot(vector.normalize(above - eyes), vector.create(0, 1, 0)), 1, 0.01, 'the window is overhead')

    local hand = eyes + vector.create(0.25, 0.1, 0.2)
    physical.aim(f, hand, above)
    physical.run(f, 10)
    f.controls:button('right', 'grip', true)
    physical.run(f, 2)
    for step = 1, 20 do
      physical.aim(f, hand, above + vector.create(-0.02, 0, 0.015) * step)
      physical.run(f, 2)
    end
    f.controls:button('right', 'grip', false)
    physical.run(f, 2)
    expect.truthy(vector.magnitude(physical.position(f, 'window') - start) > 0.2, 'the grab moves it')
    local crown = vector.create(head:mul(0, 1, 0, 0))
    local pose = overhead()
    expect.truthy(vector.dot(vector.create(pose:mul(0, 1, 0, 0)), crown) > 0.9, 'its top stays towards the crown')
    local front = vector.create(pose:mul(0, 0, 1, 0))
    local toward = vector.normalize(eyes - vector.create(pose:getPosition()))
    expect.truthy(vector.dot(front, toward) > 0.99, 'and it faces the user')
    physical.act(f, 'history/undo')
    expect.near(vector.magnitude(physical.position(f, 'window') - start), 0, 1e-5, 'undo returns it')
    physical.close(f)
  end
)

return test
