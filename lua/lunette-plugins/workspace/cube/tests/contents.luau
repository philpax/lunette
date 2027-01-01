-- Covers what the tiles show: the panels of each workspace, hidden ones and toolkit panels included, and the pinned
-- panels in every tile, within the panel budget, without a change to any panel, and names or a placeholder for each
-- workspace.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

-- The panels that the switcher drew in one frame, by the title that a panel without a frame shows, and its labels.
local function drawn(env: fixture.Fixture): { [string]: number }
  table.clear(env.native.events.draw)
  env.controls:draw()
  local texts: { [string]: number } = {}
  for _, call in env.native.events.draw do
    local text = call[2]
    if call[1] == 'text' and type(text) == 'string' then
      texts[text] = (texts[text] or 0) + 1
    end
  end
  return texts
end

test('a tile shows its workspace by name and miniature, with its hidden panels and the pinned ones', function(): ()
  local env = fixture.new()
  local web = fixture.named(env.ws, 'Web')
  local here, there, pinned = env:window(1), env:window(2), env:window(3)
  here.source.title, there.source.title, pinned.source.title = 'editor', 'browser', 'clock'
  assert(env.ws:assign(there :: any, web))
  assert(env.ws:pin(pinned :: any))
  expect.truthy(there.hidden, 'a panel of the other workspace is hidden')
  local pose = { there.pose:unpack(true) }
  local before = drawn(env)
  expect.equal(before.browser, nil, 'and draws nowhere')
  local pins = before.clock or 0
  env:toggle()
  local shown = drawn(env)
  expect.equal(shown.Main, 1, 'the active workspace is named')
  expect.equal(shown.Web, 1, 'and so is the other')
  expect.equal(shown.Active, 1, 'one tile says that it is active')
  expect.equal(shown.browser, 1, "the hidden panel shows in its workspace's miniature")
  expect.equal(shown.editor, (before.editor or 0) + 1, 'the active workspace shows its own')
  expect.equal(shown.clock, pins + 2, 'the pinned panel shows in both')
  expect.truthy(there.hidden, 'drawing a panel does not show it')
  for index, value in { there.pose:unpack(true) } do
    expect.equal(value, pose[index], 'or move it')
  end
  local hiding = pinned.setHidden(pinned, assert(env.registry.context), true)
  env:run(30)
  expect.equal(drawn(env).clock, nil, 'a pinned panel that something hides shows in neither')
  hiding:dispose()
  env:close()
end)

test('an unnamed workspace has a placeholder, and a panel that opens or closes changes its tile', function(): ()
  local env = fixture.new()
  local made = env.ws:create()
  env:window(1).source.title = 'editor'
  env.ws:activate(fixture.named(env.ws, 'Main'))
  env:toggle()
  expect.equal(drawn(env).Unnamed, 1)
  local source = env.registry.service:forSource(env.native.newWindow(1) :: any)
  expect.equal(drawn(env).editor, 1)
  assert(source):destroy(assert(env.registry.context))
  env:run()
  expect.equal(drawn(env).editor, nil, 'a closed panel leaves its miniature')
  expect.truthy(made.id ~= env.ws:active().id)
  env:close()
end)

test('the panel budget goes to the tiles nearest the cursor, and a tile says what it leaves out', function(): ()
  local env = fixture.new { config = { panels = 3 } }
  local web = fixture.named(env.ws, 'Web')
  for index = 1, 4 do
    local panel = env:window(index)
    panel.source.title = 'near'
    panel.setHidden(panel, assert(env.registry.context), true)
  end
  for index = 5, 6 do
    local panel = env:window(index)
    panel.source.title = 'far'
    assert(env.ws:assign(panel :: any, web))
  end
  env:toggle()
  local shown = drawn(env)
  expect.equal(shown.near, 3, "the cursor's tile takes the budget first")
  expect.equal(shown.far, nil, 'and leaves none')
  expect.equal(shown['Main (+1 panels)'] or shown['Main (+1 pan...'], 1, 'the tile counts what it leaves out')
  env:close()
end)

test('every tile takes its own panels from the budget before any takes a pinned one', function(): ()
  local env = fixture.new { config = { panels = 3 } }
  local web = fixture.named(env.ws, 'Web')
  local pinned = env:window(1)
  pinned.source.title = 'clock'
  assert(env.ws:pin(pinned :: any))
  local pins = drawn(env).clock or 0
  for index = 2, 3 do
    local panel = env:window(index)
    panel.source.title = 'far'
    assert(env.ws:assign(panel :: any, web))
  end
  env:toggle()
  local shown = drawn(env)
  expect.equal(shown.far, 2, 'the farther tile shows its own panels')
  expect.equal(shown.clock, pins + 1, 'and what is left goes to the tile at the cursor')
  env:close()
end)

test('a toolkit panel of another workspace is drawn, and its owner’s hiding is respected', function(): ()
  local env = fixture.new { entries = { 'ui-host', 'ui-standard' } }
  local observed = env.session:observe(uiHost.capability)
  local host, owner = assert(observed.service), assert(observed.context)
  local panel = host:newPanel(owner, {
    name = 'notes',
    width = 0.3,
    height = 0.2,
    pose = lovr.math.newMat4():translate(0, 1.5, -0.8),
  })
  panel.root:bind {
    render = function(): ()
      panel.root:submit(uiHost.element('lunette/button', { label = 'Remember', onActivate = function(): () end }))
    end,
  }
  env:run(2)
  local surface = assert(panel:surface())
  assert(env.ws:assign(surface, fixture.named(env.ws, 'Web')))
  env:run()
  expect.truthy(panel.hidden, 'the panel is hidden with its workspace')
  local pass: any = env.native.events.pass
  local draws = pass:getStats().draws
  expect.truthy(
    host:drawAt(surface, pass, lovr.math.newMat4(), 0.1, 1) and pass:getStats().draws > draws,
    'it still draws elsewhere'
  )
  expect.falsy(host:drawAt(surface, pass, lovr.math.newMat4(), 0.1, 0), 'but not at no opacity')
  expect.truthy(panel.hidden, 'and stays hidden')
  panel:setVisible(false)
  expect.falsy(host:drawAt(surface, pass, lovr.math.newMat4(), 0.1, 1), 'a panel that its owner closed does not draw')
  env:toggle()
  expect.equal(drawn(env).Web, 1)
  env:close()
end)

return test
