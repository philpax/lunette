-- A session with the captured mouse and keyboard on the shipped desktop: drag a panel until it aligns with its neighbour,
-- undo, and type into a window.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

test('Super+drag aligns a panel with its neighbour, Super+Z returns it, and typing then reaches a window', function()
  local f = physical.boot()
  -- The panel faces the head from above, so it stands level once it is as high as its neighbour.
  f.panels.window:setPose(lovr.math.newMat4():translate(0, 1.6, -1):rotate(math.atan(0.1), 1, 0, 0))
  -- Near enough for its alignments to pull at full strength.
  f.panels.other:setPose(lovr.math.newMat4():translate(-0.85, 1.5, -1))
  physical.step()
  physical.focus(f, 'window')
  local start = physical.position(f, 'window')
  local beside = physical.position(f, 'other').y
  physical.press(f, 'lgui')
  physical.step()
  physical.button(f, 1, true)
  physical.step()
  -- The cursor moves on while the panel holds the alignment, so the same height twice is a snap.
  local steps, aligned = 0, 0
  while aligned < 2 do
    physical.move(f, 0, 1)
    aligned = if math.abs(physical.position(f, 'window').y - beside) < 1e-5 then aligned + 1 else 0
    steps += 1
    assert(steps < 200, 'the drag never aligns the panel')
  end
  physical.button(f, 1, false)
  physical.step()
  physical.release(f, 'lgui')
  physical.move(f, 0, 30)
  expect.near(physical.position(f, 'window').y, beside, 1e-5, 'the release leaves the panel aligned')
  physical.chord(f, 'lgui', 'z')
  expect.near(vector.magnitude(physical.position(f, 'window') - start), 0, 1e-5, 'undo returns it')
  expect.equal(physical.received(f), '', 'the window has received no part of this')
  physical.focus(f, 'other')
  physical.type(f, 'hi')
  expect.equal(physical.received(f), 'other +h, other -h, other +i, other -i', 'and typing reaches the clicked window')
  physical.close(f)
end)

return test
