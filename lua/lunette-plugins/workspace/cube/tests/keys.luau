-- Covers the keys of the open switcher: the cursor starts on the active workspace, each key moves it one tile, Enter
-- chooses, and no key reaches an application until the switcher has closed.
local testing = require '@testing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

test('it opens on the active workspace and Enter there closes it without a change', function(): ()
  local env = fixture.new()
  local main = env.ws:active().id
  expect.equal(env:status(), nil, 'the switcher starts closed')
  env:toggle()
  expect.equal(env:status(), 'Stay in Main', 'the cursor starts on the active workspace')
  env:press { 'return' }
  expect.equal(env:status(), nil, 'choosing the active workspace closes the switcher')
  expect.equal(env.ws:active().id, main, 'and switches nothing')
  expect.equal(#env.ws:list(), 2, 'and creates nothing')
  env:close()
end)

test('the arrow and page keys move the cursor one tile and Enter switches', function(): ()
  local env = fixture.new()
  local web = fixture.named(env.ws, 'Web')
  assert(env.grid:place(web, vector.pack(1, 1, -1)))
  env:toggle()
  env:press { 'right' }
  expect.equal(env:status(), 'New workspace', 'the tile to the right is free')
  env:press { 'up' }
  env:press { 'pageup' }
  expect.equal(env:status(), 'Switch to Web', 'Page Up moves away from the user')
  env:press { 'pagedown' }
  env:press { 'down' }
  env:press { 'left' }
  expect.equal(env:status(), 'Stay in Main', 'the opposite keys return')
  env:press { 'right' }
  env:press { 'up' }
  env:press { 'pageup' }
  env:press { 'return' }
  expect.equal(env.ws:active().id, web, 'Enter switches to the workspace at the cursor')
  expect.equal(env:status(), nil, 'and closes the switcher')
  env:close()
end)

test('W, A, S, and D move the cursor as the arrow keys do', function(): ()
  local env = fixture.new()
  local web = fixture.named(env.ws, 'Web')
  for key, cell in
    { w = vector.pack(0, 1, 0), a = vector.pack(-1, 0, 0), s = vector.pack(0, -1, 0), d = vector.pack(1, 0, 0) }
  do
    assert(env.grid:place(web, cell))
    env:toggle()
    env:press { key :: KeyCode }
    expect.equal(env:status(), 'Switch to Web', key .. ' moves one tile')
    env:toggle()
  end
  env:close()
end)

test('Enter on a free tile creates a workspace in that cell', function(): ()
  local env = fixture.new()
  env:toggle()
  for _ = 1, 4 do
    env:press { 'down' }
  end
  env:press { 'return' }
  local made = env.ws:active()
  expect.equal(made.name, nil, 'the new workspace is unnamed and active')
  expect.equal(#env.ws:list(), 3, 'one workspace was created')
  expect.equal(env.grid:cell(made.id), vector.pack(0, -4, 0), 'in the cell at the cursor, beyond the first volume')
  env:close()
end)

test('no key reaches an application while the switcher is open, and every key does afterwards', function(): ()
  local env = fixture.new()
  env:press { 'a' }
  expect.equal(table.concat(env.delivered, ','), 'a', 'keys are delivered before')
  env:toggle()
  table.clear(env.delivered)
  for _, key in { 'a', 'left', 'tab', 'space', 'f4', 'lctrl' } :: { KeyCode } do
    env:press { key }
  end
  -- A workspace shortcut belongs to the open switcher as any other key does.
  env:press { 'lgui', '2' }
  expect.equal(#env.delivered, 0, 'the open switcher takes every key')
  expect.truthy(env:captured(), 'through a session that holds key routing')
  env:toggle()
  expect.falsy(env:captured(), 'which ends as it closes')
  table.clear(env.delivered)
  env:press { 'b' }
  expect.equal(table.concat(env.delivered, ','), 'b', 'the keys are free again')
  env:close()
end)

test('a held arrow repeats and a held Enter does not choose twice', function(): ()
  local env = fixture.new()
  env:toggle()
  lovr.keypressed('right', 0, false)
  lovr.keypressed('right', 0, true)
  lovr.keypressed('right', 0, true)
  lovr.keyreleased('right', 0)
  lovr.keypressed('return', 0, false)
  lovr.keypressed('return', 0, true)
  lovr.keyreleased('return', 0)
  env:run()
  expect.equal(env.grid:cell(env.ws:active().id), vector.pack(3, 0, 0), 'each repeat moves one tile')
  expect.equal(#env.ws:list(), 3, 'one workspace was created')
  expect.equal(#env.delivered, 0, 'a repeat follows its press')
  env:close()
end)

return test
