-- A session with the controllers on the shipped desktop, without a mouse or a keyboard: carry a panel until it aligns with
-- its neighbour, let go, and undo from the wrist menu.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local HAND = vector.create(0.2, 1.2, -0.2)

test('a grip carries a panel into line with its neighbour, and the wrist menu undoes it', function()
  local f = physical.boot { captured = false }
  -- The panel faces the head from above, so it stands level once it is as high as its neighbour.
  f.panels.window:setPose(lovr.math.newMat4():translate(0, 1.6, -1):rotate(math.atan(0.1), 1, 0, 0))
  -- Near enough for its alignments to pull at full strength.
  f.panels.other:setPose(lovr.math.newMat4():translate(-0.85, 1.5, -1))
  physical.run(f, 2)
  local start = physical.position(f, 'window')
  local beside = physical.position(f, 'other').y
  physical.aim(f, HAND, start)
  physical.run(f, 10)
  f.controls:button('right', 'grip', true)
  physical.run(f, 2)
  -- The hand turns on while the panel holds the alignment, so the same height twice is a snap.
  local steps, aligned = 0, 0
  while aligned < 2 do
    steps += 1
    physical.aim(f, HAND, start - vector.create(0, steps * 0.002, 0))
    physical.run(f, 4)
    aligned = if math.abs(physical.position(f, 'window').y - beside) < 1e-5 then aligned + 1 else 0
    assert(steps < 200, 'the grab never aligns the panel')
  end
  f.controls:button('right', 'grip', false)
  physical.run(f, 2)
  physical.aim(f, HAND, start + vector.create(0, 1, 0))
  physical.run(f, 10)
  expect.near(physical.position(f, 'window').y, beside, 1e-5, 'the release leaves the panel aligned')
  physical.act(f, 'history/undo')
  expect.near(vector.magnitude(physical.position(f, 'window') - start), 0, 1e-5, 'undo returns it')
  expect.equal(physical.received(f), '', 'the window has received no part of this')
  physical.close(f)
end)

return test
