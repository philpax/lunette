-- Covers the cube switcher in the whole shipped desktop with a captured mouse and keyboard: it takes the keys from the
-- focused window without taking its focus, and a choice sends the keys to the workspace that slides in.
local testing = require '@testing'
local workspaces = require '@lunette-contracts/workspaces'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot { settings = { ['desktop/workspaces'] = { names = { 'one', 'two' } } } }
local ws = f.owner:require(workspaces.capability)
local one, two = ws:active().id, ''
for _, workspace in ws:list() do
  if workspace.name == 'two' then
    two = workspace.id
  end
end
assert(two ~= '')

test('the open switcher takes the keys and gives them back to the window that had them', function(): ()
  physical.focus(f, 'window')
  physical.type(f, 'a')
  expect.equal(physical.received(f), 'window +a, window -a', 'the window has the keys')
  physical.settle(f)
  physical.chord(f, 'lgui', 'o')
  physical.type(f, 'b')
  physical.chord(f, 'right')
  -- The mouse is on the switcher now, whatever lies behind it.
  physical.move(f, 30, 10)
  expect.truthy(physical.hovered(f) ~= f.panels.window, 'the switcher covers the window')
  physical.chord(f, 'escape')
  expect.equal(physical.received(f), '', 'the window receives nothing')
  expect.equal(table.concat(f.changes, ', '), '', 'and keeps its focus')
  physical.move(f, -30, -10)
  physical.type(f, 'c')
  expect.equal(physical.received(f), 'window +c, window -c', 'the keys return with Escape')
  expect.equal(ws:active().id, one)
end)

test('a choice slides to the other workspace, whose last window takes the keys', function(): ()
  assert(ws:assign(f.panels.other :: any, two))
  assert(ws:activate(two))
  physical.focus(f, 'other')
  assert(ws:activate(one))
  physical.focus(f, 'window')
  physical.away(f)
  physical.chord(f, 'lgui', 'o')
  physical.chord(f, 'right')
  physical.chord(f, 'return')
  expect.equal(ws:active().id, two, 'the choice switches')
  expect.truthy(f.panels.other.hidden and f.panels.window.hidden, 'through the slide, which holds both windows hidden')
  physical.settle(f)
  physical.type(f, 'd')
  expect.equal(physical.received(f), '', 'no window takes the keys while the slide runs')
  for _ = 1, 30 do
    physical.step()
  end
  expect.falsy(f.panels.other.hidden, 'the window shows once the slide ends')
  physical.type(f, 'e')
  expect.equal(physical.received(f), 'other +e, other -e', 'the window that had the focus there takes them')
  physical.close(f)
end)

return test
