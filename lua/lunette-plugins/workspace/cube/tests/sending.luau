-- Covers the switcher that sends panels: a choice moves them to a workspace or to a new one in a free tile, and the user
-- stays in the active workspace.
local testing = require '@testing'
local menu = require '@lunette-contracts/menu'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

test('the chord sends the panel under the cursor to the chosen workspace', function(): ()
  local env = fixture.new()
  local main, web = env.ws:active().id, fixture.named(env.ws, 'Web')
  assert(env.grid:place(web, vector.pack(1, 0, 0)))
  local panel = env:window(1)
  env:press { 'lgui', 'lctrl', 'o' }
  expect.equal(env:status(), nil, 'nothing is under the cursor yet')
  local mouse = env:mouse()
  env:point(mouse, vector.pack(0, 1.5, -1.2), false)
  env:press { 'lgui', 'lctrl', 'o' }
  expect.equal(env:status(), 'Leave the panel in Main', 'the cursor starts on the active workspace')
  env:press { 'd' }
  expect.equal(env:status(), 'Send the panel to Web')
  env:press { 'return' }
  expect.equal(env:status(), nil, 'a choice closes the switcher')
  expect.truthy(env.ws:memberships(panel :: any)[web], 'the panel is in the chosen workspace')
  expect.equal(env.ws:active().id, main, 'and the user stays')
  expect.falsy(env:captured(), 'nothing holds the keys')
  env:close()
end)

test('the context menu sends to a new workspace in a free tile, and Escape sends nothing', function(): ()
  local env = fixture.new()
  local main = env.ws:active().id
  local panel = env:window(1)
  local menus = assert(env.session:observe(menu.capability).service)
  local function pick(): ()
    for _, row in menus:listPanel(panel :: any) do
      if row.id == 'desktop/workspace-cube/send' then
        expect.equal(menus:invokePanel(row.id, panel :: any, row.token).kind, 'invoked')
        env:run()
        return
      end
    end
    error 'the context menu does not offer the cube'
  end
  pick()
  env:press { 'w' }
  expect.equal(env:status(), 'Send the panel to a new workspace')
  env:press { 'escape' }
  expect.equal(env:status(), nil)
  expect.truthy(env.ws:memberships(panel :: any)[main], 'the panel stays')
  expect.equal(#env.ws:list(), 2, 'and no workspace is created')
  pick()
  env:press { 'w', 'w' }
  env:press { 'return' }
  local made = assert(next(env.ws:memberships(panel :: any)))
  expect.truthy(made ~= main, 'the panel moved')
  expect.equal(env.grid:cell(made), vector.pack(0, 2, 0), 'to a workspace in the chosen tile')
  expect.equal(env.ws:active().id, main, 'and the user stays')
  env:toggle()
  expect.equal(env:status(), 'Stay in Main', 'the next switcher switches again')
  env:close()
end)

test('a panel that closes while the switcher is open is not sent', function(): ()
  local env = fixture.new()
  local panel = env:window(1)
  local mouse = env:mouse()
  env:point(mouse, vector.pack(0, 1.5, -1.2), false)
  env:press { 'lgui', 'lctrl', 'o' }
  env:press { 'w' }
  panel:destroy(assert(env.registry.context))
  env:press { 'return' }
  expect.equal(#env.ws:list(), 2, 'no workspace is created for it')
  expect.equal(env:status(), nil, 'and the switcher closes')
  env:close()
end)

return test
