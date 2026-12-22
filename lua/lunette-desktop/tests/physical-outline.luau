-- The outlines on the shipped desktop, which show where the keys go: around the panel that has them, and on the frame that
-- the mouse cursor is on instead.
local testing = require '@testing'
local wristMenu = require '@testing/wrist-menu'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

local function outline(name: physical.Name): string
  return physical.outline(f, f.panels[name])
end

test('the panel that has the keys keeps its outline in empty space and under a hidden cursor', function()
  physical.point(f, 'window')
  physical.step()
  expect.equal(outline 'window', 'typed', 'the panel under the cursor')
  physical.away(f)
  physical.step()
  expect.equal(outline 'window', 'typed', 'in empty space')
  for _ = 1, 8 do
    physical.step(0.5)
  end
  expect.equal(outline 'window', 'typed', 'and after the cursor hides')
  expect.equal(outline 'other', 'none', 'no other panel shows one')
end)

test('a frame or a titlebar under the cursor lights instead of the panel that has focus', function()
  physical.point(f, 'window')
  physical.titlebar(f, 'window')
  physical.step()
  expect.equal(outline 'window', 'lit', 'its own titlebar')
  physical.point(f, 'window')
  physical.edge(f, 'window')
  physical.step()
  expect.equal(outline 'window', 'lit', 'its own frame')
  physical.point(f, 'window')
  physical.point(f, 'mirror')
  physical.titlebar(f, 'mirror')
  physical.step()
  expect.equal(outline 'mirror', 'lit', 'the titlebar of a mirror')
  physical.point(f, 'mirror')
  physical.step()
  expect.equal(outline 'mirror', 'typed', 'and the mirror again once the cursor is on its picture')
end)

test('a panel under the transform lock and a toolkit panel show where the keys go too', function()
  physical.point(f, 'window')
  f.panels.window:setTransformLocked(f.owner :: any, true)
  physical.step()
  expect.equal(outline 'window', 'typed', 'a panel without a frame shows an outline')
  physical.titlebar(f, 'window')
  physical.step()
  expect.equal(outline 'window', 'lit', 'which its titlebar lights')
  f.panels.window:setTransformLocked(f.owner :: any, false)
  physical.point(f, 'window')
  physical.chord(f, 'lgui', 'm')
  physical.step()
  local list = assert(f.ui:panel(wristMenu.LIST)):surface()
  expect.equal(physical.outline(f, list), 'typed', 'the menu that opened with focus')
  physical.point(f, 'other')
  physical.step()
  expect.falsy(physical.outline(f, list) == 'typed', 'until the mouse moves on')
  physical.close(f)
end)

return test
