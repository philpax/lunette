-- Covers the undo and redo bindings and the Undo and Redo menu and panel actions, each labelled with the entry it would
-- apply.
local testing = require '@testing'
local expect = testing.expect
local bindings = require '@lunette-contracts/bindings'
local menu = require '@lunette-contracts/menu'
local fixture = require './support/fixture'

local test = testing.suite()

local function press(f: fixture.Fixture, keys: { KeyCode }): ()
  for _, key in keys do
    f.native.events.held[key] = true
    lovr.keypressed(key, 0, false)
  end
  for _, key in keys do
    f.native.events.held[key] = nil
  end
  f.session:update()
end

test('the menu actions name the entry they would apply, and a stale row applies nothing', function()
  local f = fixture.start { before = { 'menu' } }
  fixture.handle(f)
  local observed = f.session:observe(menu.capability)
  local menus = assert(observed.service)
  local function row(id: string): menu.Descriptor
    for _, descriptor in menus:list() do
      if descriptor.id == id then
        return descriptor
      end
    end
    error('no row ' .. id)
  end
  expect.equal(row('history/undo').label, 'Undo', 'an empty history offers a bare Undo')
  expect.equal(row('history/undo').disabledReason, 'Nothing to undo', 'which is disabled')
  expect.equal(row('history/redo').disabledReason, 'Nothing to redo')
  fixture.set(f, 'a', 1)
  local stale = row 'history/undo'
  expect.equal(stale.label, 'Undo set a', 'Undo names the entry it would apply')
  expect.falsy(stale.disabledReason, 'and is enabled')
  fixture.set(f, 'b', 2)
  expect.equal(row('history/undo').label, 'Undo set b', 'a record renames it')
  expect.equal(menus:invoke('history/undo', stale.token).kind, 'unavailable', 'a stale row applies nothing')
  expect.equal(f.values.b, 2)
  expect.equal(menus:invoke('history/undo', row('history/undo').token).kind, 'invoked', 'the current row applies')
  expect.equal(f.values.b, 0)
  expect.equal(row('history/redo').label, 'Redo set b', 'Redo names the undone entry')
  expect.equal(row('history/undo').group, 'History')
  f.session:close()
end)

test('the panel context menu lists Undo and Redo, named for the entry each would apply, on every panel', function()
  local f = fixture.start { before = { 'menu' } }
  fixture.handle(f)
  local menus = assert(f.session:observe(menu.capability).service)
  local panel = { dead = false }
  local function row(id: string): menu.PanelDescriptor
    for _, descriptor in menus:listPanel(panel :: any) do
      if descriptor.id == id then
        return descriptor
      end
    end
    error('no panel row ' .. id)
  end
  expect.equal(row('history/undo').label, 'Undo', 'an empty history lists a bare Undo')
  expect.equal(row('history/undo').disabledReason, 'Nothing to undo', 'which is disabled')
  expect.falsy(row('history/undo').enabled)
  expect.equal(menus:invokePanel('history/undo', panel :: any).kind, 'unavailable', 'and applies nothing')
  fixture.set(f, 'a', 1)
  local stale = row 'history/undo'
  expect.equal(stale.label, 'Undo set a', 'Undo names the entry it would apply')
  expect.equal(stale.group, 'History')
  expect.truthy(stale.enabled, 'and is enabled')
  fixture.set(f, 'b', 2)
  expect.equal(menus:invokePanel('history/undo', panel :: any, stale.token).kind, 'unavailable', 'a stale row')
  expect.equal(f.values.b, 2, 'applies nothing')
  local current = row 'history/undo'
  expect.equal(current.label, 'Undo set b')
  expect.equal(menus:invokePanel('history/undo', panel :: any, current.token).kind, 'invoked', 'the current row')
  expect.equal(f.values.b, 0, 'undoes the last change, whichever panel the menu opened on')
  local redo = row 'history/redo'
  expect.equal(redo.label, 'Redo set b', 'Redo names the undone entry')
  expect.equal(menus:invokePanel('history/redo', panel :: any, redo.token).kind, 'invoked')
  expect.equal(f.values.b, 2, 'and applies it again')
  f.session:close()
end)

test('the lunette modifier with Z undoes, and with Shift and Z redoes', function()
  local f = fixture.start { boot = true, before = { 'frame', 'bindings' } }
  fixture.handle(f)
  local observed = f.session:observe(bindings.capability)
  local accepted: { string } = {}
  for _, listed in assert(observed.service):list().bindings do
    if listed.entry == 'history' and listed.refused == nil then
      table.insert(accepted, listed.id)
    end
  end
  table.sort(accepted)
  expect.equal(table.concat(accepted, ' '), 'history.redo history.undo', 'both bindings are registered')
  fixture.set(f, 'a', 1)
  press(f, { 'lgui', 'z' })
  expect.equal(f.values.a, 0, 'the undo binding reverts the entry')
  press(f, { 'lgui', 'lshift', 'z' })
  expect.equal(f.values.a, 1, 'the redo binding applies it again')
  f.session:close()
end)

return test
