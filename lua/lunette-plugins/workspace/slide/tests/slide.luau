-- Covers the slide between two workspaces: the switch happens at once, both sets draw displaced while the incoming panels
-- take no input, no pose or file changes, focus goes where an instant switch would send it, and every end shows the
-- right panels.
local testing = require '@testing'
local lunette = require '@lunette'
local accessibility = require '@lunette-contracts/accessibility'
local contract = require '@lunette-contracts/workspace-slide'
local focus = require '@lunette-contracts/focus'
local grid = require '@lunette-contracts/workspace-grid'
local panels = require '@lunette-contracts/panels'
local uiHost = require '@lunette-contracts/ui-host'
local workspaces = require '@lunette-contracts/workspaces'
local slide = require '../'
local expect = testing.expect
local test = testing.suite()

type Desk = {
  session: testing.Session,
  native: testing.Native,
  ws: workspaces.Service,
  grid: grid.Service,
  slide: contract.Service,
  registry: panels.Service,
  owner: testing.Context,
  main: workspaces.Id,
  web: workspaces.Id,
  close: () -> (),
}

local function boot(config: slide.Config?, extra: { testing.Entry }?): Desk
  local native = testing.native()
  local seat = lunette.newSeat { name = 'slide' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  local entries: { testing.Entry } = {
    'frame',
    'theme',
    'surfaces',
    'panels',
    'drops',
    'focus',
    'interaction',
    'accessibility',
    'ui-host',
    'desktop/render',
    'desktop/keyboard-focus',
    {
      id = 'desktop/workspaces',
      definition = require('@lunette-plugins/workspace/service').definition,
      config = { names = { 'Main', 'Web' } },
    },
    'desktop/workspace-grid',
    { id = 'desktop/workspace-slide', definition = slide.definition, config = config },
  }
  for _, entry in extra or {} do
    table.insert(entries, entry)
  end
  local session = testing.boot(entries, { native = native })
  local ws = assert(session:observe(workspaces.capability).service)
  local registry = session:observe(panels.capability)
  local ids: { [string]: workspaces.Id } = {}
  for _, workspace in ws:list() do
    ids[workspace.name or ''] = workspace.id
  end
  return {
    session = session,
    native = native,
    ws = ws,
    grid = assert(session:observe(grid.capability).service),
    slide = assert(session:observe(contract.capability).service),
    registry = assert(registry.service),
    owner = assert(registry.context),
    main = ids.Main,
    web = ids.Web,
    close = function(): ()
      seat:destroy()
      session:close()
    end,
  }
end

local function window(desk: Desk, id: number, title: string, x: number, workspace: workspaces.Id?): panels.WindowPanel
  local source = desk.native.newWindow(id)
  source.title = title
  local panel = desk.registry:fromWindow(desk.owner, source, {
    pose = lovr.math.newMat4():translate(x, 1.5, -1),
    width = 0.8,
  })
  if workspace then
    assert(desk.ws:assign(panel :: any, workspace))
  end
  desk.session:update(0.016)
  return panel
end

-- Where each panel drew its placeholder title in one frame, in runtime space.
local function drawn(desk: Desk): { [string]: vector }
  table.clear(desk.native.events.draw)
  desk.session:draw()
  local found: { [string]: vector } = {}
  for _, call in desk.native.events.draw do
    local text, at = call[2], call[3]
    if call[1] == 'text' and type(text) == 'string' and type(at) == 'userdata' then
      local pose = lovr.math.mat4(call.transform):mul(at :: any)
      found[text] = vector.pack(pose:getPosition())
    end
  end
  return found
end

local function elements(pose: Mat4): string
  return table.concat({ pose:unpack(true) } :: any, ' ')
end

test('the switch is at once, both sets draw displaced, and the panels show where they were', function(): ()
  local desk = boot { distance = 0.4, duration = 0.2 }
  local editor, browser = window(desk, 1, 'editor', -0.2), window(desk, 2, 'browser', 0.3, desk.web)
  local clock = window(desk, 3, 'clock', 1.5)
  assert(desk.ws:pin(clock :: any))
  desk.session:update(0.016)
  local poses = { elements(editor.pose), elements(browser.pose), elements(clock.pose) }
  local files = table.clone(desk.native.events.files)
  local writes = desk.native.events.writes
  expect.truthy(desk.slide:activate(desk.web))
  expect.equal(desk.ws:active().id, desk.web, 'the workspace changes before the slide')
  expect.truthy(desk.slide:running())
  files['workspaces.saved'] = desk.native.events.files['workspaces.saved']
  desk.session:update(0.1)
  local during = drawn(desk)
  expect.near(during.editor.x, -0.2 - 0.2, 1e-3, 'the outgoing panel has moved half of the way to the left')
  expect.near(during.browser.x, 0.3 + 0.2, 1e-3, 'the incoming one comes from the right')
  expect.equal(during.clock, nil, 'the slide does not draw the pinned panel')
  expect.truthy(editor.hidden and browser.hidden, 'neither set takes input')
  expect.falsy(clock.hidden, 'the pinned panel stays')
  desk.session:update(0.11)
  expect.falsy(desk.slide:running(), 'the slide ends')
  expect.truthy(editor.hidden, 'the outgoing panel stays hidden')
  expect.falsy(browser.hidden, 'the incoming one shows')
  expect.equal(next(drawn(desk)), nil, 'and nothing draws displaced')
  expect.equal(elements(editor.pose), poses[1], 'no pose changed')
  expect.equal(elements(browser.pose), poses[2])
  expect.equal(elements(clock.pose), poses[3])
  expect.equal(desk.native.events.writes, writes, 'the arrangement was not saved')
  for name, text in desk.native.events.files do
    expect.equal(text, files[name], `{name} did not change for the slide`)
  end
  desk.close()
end)

test('the direction follows the cells as the user sees them', function(): ()
  local desk = boot { distance = 0.4, duration = 0.2 }
  window(desk, 1, 'browser', 0, desk.web)
  -- The user faces +X, so the right is +Z and away is +X.
  desk.native.events.headPose:set(lovr.math.newMat4():translate(0, 1.5, 0):rotate(-math.pi / 2, 0, 1, 0))
  local expected = {
    [vector.pack(1, 0, 0)] = vector.pack(0, 0, 1),
    [vector.pack(0, 3, 0)] = vector.pack(0, 1, 0),
    [vector.pack(0, 0, -2)] = vector.pack(1, 0, 0),
  }
  for cell, direction in expected do
    assert(desk.grid:place(desk.web, cell))
    assert(desk.slide:activate(desk.web))
    -- Half of the way through, the incoming panel still has half of the distance to go.
    desk.session:update(0.1)
    local offset = drawn(desk).browser - vector.pack(0, 1.5, -1)
    expect.near(vector.magnitude(offset - direction * 0.2), 0, 1e-3, `the panel comes from the side of cell {cell}`)
    desk.ws:activate(desk.main)
  end
  desk.close()
end)

test('focus reaches the panel that last held it once the panels show', function(): ()
  local desk = boot { duration = 0.2 }
  local editor, browser = window(desk, 1, 'editor', -0.5), window(desk, 2, 'browser', 0.5, desk.web)
  local keys = desk.session:observe(focus.capability)
  local service, owner = assert(keys.service), assert(keys.context)
  local function take(panel: panels.WindowPanel): ()
    service:register(owner, { kind = 'native', sink = panel.source.sink }):focus()
  end
  take(editor)
  desk.ws:activate(desk.web)
  take(browser)
  desk.ws:activate(desk.main)
  expect.equal(service:focusedSink(), editor.source.sink, 'an instant switch restores focus at once')
  assert(desk.slide:activate(desk.web))
  expect.equal(service:focusedSink(), nil, 'no hidden panel takes the keys during the slide')
  desk.session:update(0.1)
  expect.equal(service:focusedSink(), nil)
  desk.session:update(0.11)
  expect.equal(service:focusedSink(), browser.source.sink, 'the incoming panel takes them as it shows')
  desk.close()
end)

test('focus that something else takes during a slide stays there', function(): ()
  local desk = boot { duration = 0.2 }
  local editor, browser = window(desk, 1, 'editor', -0.5), window(desk, 2, 'browser', 0.5, desk.web)
  local clock = window(desk, 3, 'clock', 1.5)
  assert(desk.ws:pin(clock :: any))
  local keys = desk.session:observe(focus.capability)
  local service, owner = assert(keys.service), assert(keys.context)
  desk.ws:activate(desk.web)
  service:register(owner, { kind = 'native', sink = browser.source.sink }):focus()
  desk.ws:activate(desk.main)
  service:register(owner, { kind = 'native', sink = editor.source.sink }):focus()
  assert(desk.slide:activate(desk.web))
  service:register(owner, { kind = 'native', sink = clock.source.sink }):focus()
  desk.session:update(0.1)
  desk.session:update(0.11)
  expect.equal(service:focusedSink(), clock.source.sink, 'the slide does not take it back')
  desk.close()
end)

test('a second switch during a slide ends it in the right state', function(): ()
  local desk = boot { duration = 0.2 }
  local editor, browser = window(desk, 1, 'editor', -0.5), window(desk, 2, 'browser', 0.5, desk.web)
  assert(desk.slide:activate(desk.web))
  desk.session:update(0.05)
  desk.ws:activate(desk.main)
  expect.falsy(desk.slide:running(), 'an instant switch ends the slide')
  expect.truthy(not editor.hidden and browser.hidden, 'the workspace that it chose shows')
  assert(desk.slide:activate(desk.web))
  desk.session:update(0.05)
  assert(desk.slide:activate(desk.main))
  expect.truthy(desk.slide:running(), 'a second slide replaces the first')
  desk.session:update(0.3)
  expect.truthy(not editor.hidden and browser.hidden)
  desk.close()
end)

test('it switches at once under reduced motion, without a cell to slide from, and by configuration', function(): ()
  local desk = boot { duration = 0.2 }
  local browser = window(desk, 1, 'browser', 0.5, desk.web)
  local comfort = assert(desk.session:observe(accessibility.capability).service)
  comfort:update { reducedMotion = true }
  assert(desk.slide:activate(desk.web))
  expect.truthy(not desk.slide:running() and not browser.hidden, 'reduced motion shows the panels at once')
  comfort:update { reducedMotion = false }
  desk.native.events.headTracked = false
  assert(desk.slide:activate(desk.main))
  expect.truthy(not desk.slide:running() and browser.hidden, 'and so does an unknown direction')
  desk.native.events.headTracked = true
  local ok, reason = desk.slide:activate 'missing'
  expect.truthy(not ok and reason, 'a workspace that does not exist is refused')
  expect.equal(desk.ws:active().id, desk.main)
  expect.truthy(desk.slide:activate(desk.main), 'the active workspace succeeds')
  expect.falsy(desk.slide:running(), 'without a slide')
  desk.close()
  local still = boot { duration = 0 }
  assert(still.slide:activate(still.web))
  expect.falsy(still.slide:running(), 'a duration of zero never slides')
  still.close()
end)

test('stopping the plugin during a slide shows the right panels', function(): ()
  local desk = boot { duration = 0.2 }
  local editor, browser = window(desk, 1, 'editor', -0.5), window(desk, 2, 'browser', 0.5, desk.web)
  assert(desk.slide:activate(desk.web))
  desk.session:update(0.05)
  desk.session.instances['desktop/workspace-slide']:disable()
  expect.truthy(editor.hidden and not browser.hidden, 'the active workspace shows')
  expect.equal(next(drawn(desk)), nil, 'and nothing draws displaced')
  desk.close()
end)

test('a panel that another plugin hides does not slide in', function(): ()
  local desk = boot { duration = 0.2 }
  local editor, browser = window(desk, 1, 'editor', -0.5), window(desk, 2, 'browser', 0.5, desk.web)
  local hiding = browser:hide(desk.owner)
  assert(desk.slide:activate(desk.web))
  desk.session:update(0.1)
  local during = drawn(desk)
  expect.truthy(during.editor, 'the outgoing panel slides out')
  expect.equal(during.browser, nil, 'the hidden one does not slide in')
  desk.session:update(0.2)
  expect.truthy(browser.hidden, 'and stays hidden')
  hiding:dispose()
  expect.truthy(editor.hidden and not browser.hidden)
  desk.close()
end)

test('a window that closes during a slide, and a free cell, are no trouble', function(): ()
  local desk = boot { duration = 0.2 }
  local editor = window(desk, 1, 'editor', -0.5)
  local browser = window(desk, 2, 'browser', 0.5, desk.web)
  assert(desk.slide:activate(desk.web))
  desk.session:update(0.05)
  browser:destroy(desk.owner)
  desk.session:update(0.05)
  drawn(desk)
  desk.session:update(0.2)
  local cell = vector.pack(1, 2, 0)
  local made = assert(desk.slide:create(cell))
  expect.equal(desk.ws:active().id, made.id, 'a workspace is created and active')
  expect.equal(desk.grid:cell(made.id), cell)
  local refused, reason = desk.slide:create(assert(desk.grid:cell(desk.main)))
  expect.truthy(refused == nil and reason, 'an occupied cell is refused')
  desk.ws:activate(desk.main)
  expect.falsy(editor.hidden)
  assert(desk.slide:create(vector.pack(5, 0, 0)))
  expect.truthy(desk.slide:running(), 'the workspace left slides out')
  expect.truthy(drawn(desk).editor)
  desk.session:update(0.3)
  expect.truthy(editor.hidden)
  desk.close()
end)

test('a toolkit panel slides with its workspace', function(): ()
  local desk = boot { duration = 0.2 }
  local observed = desk.session:observe(uiHost.capability)
  local host, owner = assert(observed.service), assert(observed.context)
  local panel = host:newPanel(owner, {
    name = 'notes',
    width = 0.3,
    height = 0.2,
    pose = lovr.math.newMat4():translate(0, 1.5, -0.8),
  })
  assert(desk.ws:assign(assert(panel:surface()), desk.web))
  expect.truthy(panel.hidden)
  assert(desk.slide:activate(desk.web))
  desk.session:update(0.1)
  expect.truthy(panel.hidden, 'the panel takes no input during the slide')
  desk.session:update(0.11)
  expect.falsy(panel.hidden, 'and shows at its end')
  local x, y, z = panel:pose():getPosition()
  expect.near(math.abs(x) + math.abs(y - 1.5) + math.abs(z + 0.8), 0, 1e-6, 'where it was')
  desk.close()
end)

test('a panel that the user holds stays in the hand and does not slide out', function(): ()
  for _, how in { 'activate', 'create' } do
    local desk = boot { distance = 0.4, duration = 0.2 }
    local held, left = window(desk, 1, 'held', -0.2), window(desk, 2, 'left', 0.3)
    local holder = desk.session:observe(workspaces.capability)
    local carry = holder.service:carry(holder.context, { held } :: any)
    if how == 'activate' then
      expect.truthy(desk.slide:activate(desk.web))
    else
      expect.truthy(desk.slide:create(vector.pack(0, 0, -4)))
    end
    expect.truthy(desk.slide:running(), how .. ' slides')
    desk.session:update(0.05)
    local during = drawn(desk)
    expect.truthy(during.left, 'the panel that stays behind slides out')
    expect.equal(during.held, nil, 'the held one is not drawn a second time')
    expect.falsy(held.hidden, 'and shows in place')
    carry:commit()
    desk.session:update(0.3)
    expect.truthy(not held.hidden and left.hidden, 'the slide ends in the final state')
    desk.close()
  end
end)

return test
