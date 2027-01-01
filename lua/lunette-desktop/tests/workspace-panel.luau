-- Covers the workspace panel by keyboard on the shipped desktop: where it opens, and that Escape backs out of a name and
-- then out of the panel.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local PANEL = 'desktop/workspace-menu/manage'

test('Escape leaves the name, then closes the panel, and closes it after a name is saved', function(): ()
  local f = physical.boot()
  physical.point(f, 'window')
  local function field(): any
    return f.ui:node(PANEL, 'body/editor/name')
  end
  local function press(...: KeyCode): ()
    physical.chord(f, ...)
    physical.run(f, 4)
  end
  press('lgui', 'n')
  local panel = assert(f.ui:panel(PANEL), 'the chord opens the panel')
  expect.truthy(field(), 'on the name of the active workspace')
  local x, _, z = panel:pose():getPosition()
  local away = vector.magnitude(vector.pack(x, 0, z))
  expect.truthy(away >= 0.6 and away <= 1.2, `it opens at a comfortable distance, not {away} m`)
  press 'return'
  expect.truthy(f.ui:panel(PANEL) and not field(), 'Enter saves the name and leaves the panel open')
  press 'escape'
  expect.equal(f.ui:panel(PANEL), nil, 'Escape closes it')
  table.clear(f.log)
  press 'a'
  expect.truthy(string.find(physical.received(f), 'window +a', 1, true), 'and the window has the keys again')

  press('lgui', 'n')
  press 'escape'
  expect.truthy(f.ui:panel(PANEL) and not field(), 'Escape first leaves the name')
  press 'escape'
  expect.equal(f.ui:panel(PANEL), nil, 'and then closes the panel')
  expect.falsy(string.find(physical.received(f), 'escape', 1, true), 'no Escape reaches the window')
  physical.close(f)
end)

return test
