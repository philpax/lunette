-- Covers the adjust binding on the shipped desktop: it selects a panel and opens its Settings popup, and a second press
-- undoes both.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

local function press(): ()
  physical.chord(f, 'lgui', 'e')
  physical.run(f, 4)
end

-- Whether the Settings popup of the window's titlebar is open.
local function adjusting(): boolean
  local node = f.ui:node('desktop/decorations/window/1', 'header/band/settings/popup/body')
  return node ~= nil and not node.dead
end

test('the chord adjusts the panel under the cursor and a second press stops', function(): ()
  physical.point(f, 'window')
  local target = assert(f.interaction:targetFor(f.panels.window))
  press()
  expect.truthy(f.selection:selected(target), 'the panel is selected')
  expect.truthy(adjusting(), 'and its popup is open')
  press()
  expect.falsy(f.selection:selected(target), 'the second press clears the selection')
  expect.falsy(adjusting(), 'and closes the popup')
end)

test('a second press stops while the cursor is on the popup too', function(): ()
  physical.point(f, 'window')
  press()
  local node = assert(f.ui:node('desktop/decorations/window/1', 'header/band/settings/popup/body'))
  physical.over(f, node)
  press()
  expect.falsy(adjusting(), 'the popup stands for its panel')
  expect.equal(#f.selection:targets(), 0)
end)

test('over empty space the chord adjusts the selected panel, and nothing without one', function(): ()
  physical.away(f)
  press()
  expect.falsy(adjusting(), 'nothing is selected')
  expect.equal(#f.selection:targets(), 0)
  local target = assert(f.interaction:targetFor(f.panels.window))
  assert(f.selection:select(target))
  press()
  expect.truthy(adjusting(), 'the selected panel')
  press()
  expect.falsy(adjusting())
  expect.equal(#f.selection:targets(), 0, 'and it is let go')
end)

test('over one panel of a group the chord adjusts only that panel', function(): ()
  physical.point(f, 'window')
  local window = assert(f.interaction:targetFor(f.panels.window))
  local other = assert(f.interaction:targetFor(f.panels.other))
  assert(f.selection:replace { other, window })
  press()
  local targets = f.selection:targets()
  expect.truthy(#targets == 1 and targets[1] == window, 'the panel under the cursor alone')
  expect.truthy(adjusting())
  physical.close(f)
end)

return test
