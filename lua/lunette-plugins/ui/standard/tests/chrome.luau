local testing = require '@testing'
local fixture = require '@testing/ui-host'
local selection = require '@lunette-contracts/selection'
local selectionPlugin = require '@lunette-plugins/manipulation/selection'
local expect = testing.expect
local test = testing.suite()

local function boot(): fixture.State
  return fixture.boot { standard = true, width = 0.4, height = 0.3 }
end

-- Presses the trigger at one point of a node and moves the aim by `dx` metres to the right, then releases.
local function drag(state: fixture.State, path: string, from: { number }, dx: number): ()
  local node = assert(state.panel:find(path), `no node at {path}`)
  local bounds = node:panelBounds()
  local geometry = fixture.geometry(state)
  local x, y = bounds.x + bounds.width * from[1], bounds.y + bounds.height * from[2]
  local runner = state.fixture
  runner:button('right', 'trigger', false)
  runner:aim(geometry, x, y)
  runner:step()
  runner:button('right', 'trigger', true)
  runner:step()
  for step = 1, 4 do
    runner:aim(geometry, x + dx * step / 4, y)
    runner:step()
  end
  runner:button('right', 'trigger', false)
  runner:step()
end

local function x(state: fixture.State): number
  local px = state.panel:pose():getPosition()
  return px
end

test('a titled panel shows the standard header with its detail, actions, and close button', function()
  local state = boot()
  local c = assert(state.components)
  local closed = 0
  fixture.show(
    state,
    c.Panel {
      title = 'Settings',
      detail = 'plugin/settings',
      onClose = function()
        closed += 1
      end,
      c.HeaderActions { c.Button { key = 'reset', label = 'Reset', variant = 'band' } },
      c.Body { key = 'body', c.Text { key = 'text', text = 'Content' } },
    }
  )
  expect.equal(assert(state.panel:find 'header/band/title').props.text, 'Settings', 'the band shows the title')
  expect.equal(assert(state.panel:find 'header/band/detail').props.text, 'plugin/settings', 'and the detail')
  expect.truthy(state.panel:find 'header/band/reset', 'the actions sit in the band')
  expect.truthy(state.panel:find 'body/text', 'the other children are the content')
  local reset = assert(state.panel:find 'header/band/reset'):panelBounds()
  local close = assert(state.panel:find 'header/band/close'):panelBounds()
  expect.truthy(close.x > reset.x, 'the close button comes after the actions')
  fixture.click(state, 'header/band/close')
  expect.equal(closed, 1, 'the close button calls onClose')
  state.fixture:close()
end)

test('a trigger drag on the empty part of the header moves the panel, and one on its buttons does not', function()
  local state = boot()
  local c = assert(state.components)
  local closed = 0
  fixture.show(
    state,
    c.Panel {
      title = 'Movable',
      onClose = function()
        closed += 1
      end,
      c.Body { key = 'body', c.Text { key = 'text', text = 'Content' } },
    }
  )
  local start = x(state)
  -- The spacer is the band's empty space between the title and the close button.
  drag(state, 'header/band/spacer', { 0.5, 0.5 }, 0.1)
  expect.near(x(state) - start, 0.1, 0.01, 'the panel follows the ray')
  local moved = x(state)
  drag(state, 'header/band/close', { 0.5, 0.5 }, 0)
  expect.equal(closed, 1, 'the close button still takes the press')
  expect.near(x(state), moved, 1e-6, 'pressing the close button does not move the panel')
  drag(state, 'body/text', { 0.5, 0.5 }, 0.1)
  expect.near(x(state), moved, 1e-6, 'a trigger drag on the content does not move the panel')
  state.fixture:close()
end)

test('a panel without a title has no header, and its content does not move it', function()
  local state = boot()
  local c = assert(state.components)
  fixture.show(state, c.Panel { c.Body { key = 'body', c.Text { key = 'text', text = 'Content' } } })
  expect.equal(state.panel:find 'header', nil, 'no header is shown')
  local start = x(state)
  drag(state, 'body', { 0.5, 0.5 }, 0.1)
  expect.near(x(state), start, 1e-6, 'the panel stays put')
  state.fixture:close()
end)

test('trigger grabbing uses each pointer current hit without a settled hover frame', function()
  local state = boot()
  local c = assert(state.components)
  local closed = 0
  fixture.show(
    state,
    c.Panel {
      title = 'Movable',
      onClose = function()
        closed += 1
      end,
      c.Body {},
    }
  )
  local session = assert(state.fixture.session)
  local interaction = session:observe(require('@lunette-contracts/interaction').capability)
  local offers = assert(session:observe(require('@lunette-contracts/surfaces').capability).service)
  local first = assert(interaction.service):newPointer(assert(interaction.context))
  local second = assert(interaction.service):newPointer(assert(interaction.context))
  local function update(pointer: any, path: string, down: boolean)
    local node = assert(state.panel:find(path))
    local box = node:panelBounds()
    local pose = state.panel:pose()
    local width, height = state.panel:size()
    pose:translate(box.x + box.width / 2 - width / 2, height / 2 - box.y - box.height / 2, 1)
    pointer:update({
      pose = pose,
      origin = vector.pack(pose:getPosition()),
      direction = vector.pack(0, 0, -1),
      buttons = { left = down },
      grip = false,
    }, offers:all())
  end
  update(first, 'header/band/spacer', false)
  update(first, 'header/band/close', true)
  expect.equal(first.session, nil, 'moving off the header before pressing clicks the button')
  update(first, 'header/band/close', false)
  expect.equal(closed, 1, 'the current button receives the click')
  update(first, 'header/band/close', false)
  update(second, 'header/band/spacer', false)
  update(first, 'header/band/close', true)
  expect.equal(first.session, nil, 'another pointer over the header cannot turn a click into a grab')
  update(first, 'header/band/close', false)
  update(second, 'header/band/spacer', true)
  expect.truthy(second.session, 'the header pointer still grabs at its own hit')
  state.fixture:close()
end)

test('a titled panel places the gear and quick locks left of close and after caller actions', function()
  local state = boot()
  local c = assert(state.components)
  fixture.show(
    state,
    c.Panel {
      title = 'Settings',
      onClose = function() end,
      c.HeaderActions { c.Button { key = 'reset', label = 'Reset', variant = 'band' } },
      c.Body { key = 'body' },
    }
  )
  fixture.click(state, 'header/band/settings/gear')
  state.fixture:step()
  fixture.click(state, 'header/band/settings/popup/body/input-lock')
  state.fixture:step()
  fixture.click(state, 'header/band/settings/popup/body/transform-lock')
  state.fixture:step()
  local reset = assert(state.panel:find 'header/band/reset'):panelBounds()
  local gear = assert(state.panel:find 'header/band/settings/gear'):panelBounds()
  local close = assert(state.panel:find 'header/band/close'):panelBounds()
  expect.truthy(gear.x > reset.x, 'the gear follows caller actions')
  expect.truthy(gear.x < close.x, 'the gear precedes close')
  local input = assert(state.panel:find 'header/band/settings/input-lock', 'the quick input lock appears')
  local transform = assert(state.panel:find 'header/band/settings/transform-lock', 'the quick transform lock appears')
  expect.truthy(input:panelBounds().x < gear.x, 'the input lock sits left of the gear')
  expect.truthy(transform:panelBounds().x < gear.x, 'the transform lock sits left of the gear')
  state.fixture:close()
end)

test('propertiesControl false removes the Settings control', function()
  local state = boot()
  local c = assert(state.components)
  fixture.show(
    state,
    c.Panel {
      title = 'Plain',
      propertiesControl = false,
      onClose = function() end,
      c.Body { key = 'body' },
    }
  )
  expect.equal(state.panel:find 'header/band/settings', nil, 'no Settings control is shown')
  state.fixture:close()
end)

test(
  'a narrow toolkit header toggles selection while input locked and reports when the transform lock bars a group',
  function()
    local state = fixture.boot { standard = true, width = 0.13, height = 0.3, plugins = { selectionPlugin.definition } }
    local c = assert(state.components)
    local service = assert(state.fixture.session:observe(selection.capability).service)
    fixture.show(state, c.Panel { title = string.rep('Long title ', 10), onClose = function() end })
    local path = 'header/band/selection'
    local surface = assert(state.panel:surface())
    local target = assert(service:forSurface(surface))
    state.panel:setLocked(true)
    state.panel:setTransformLocked(true)
    fixture.click(state, path .. '/face')
    state.fixture:step()
    expect.truthy(service:selected(target), 'both locks still allow single selection')
    expect.truthy(assert(state.panel:find(path)).props.active, 'the header shows membership')
    fixture.click(state, path .. '/face')
    expect.falsy(service:selected(target), 'the selected panel can also leave the selection')

    local other =
      state.service:newPanel(state.owner, { name = 'other', pose = lovr.math.newMat4():translate(2, 1, -2) })
    expect.truthy(service:select(assert(service:forSurface(assert(other:surface())))), 'another panel is selected')
    state.fixture:step()
    expect.truthy(assert(state.panel:find(path)).props.disabledReason, 'a transform lock prevents joining a group')
    fixture.click(state, path .. '/face')
    expect.falsy(service:selected(target), 'a refused toggle leaves membership unchanged')
    state.panel:setTransformLocked(false)
    state.fixture:step()
    expect.falsy(assert(state.panel:find(path)).props.disabledReason, 'unlocking makes the toggle available')
    fixture.click(state, path .. '/face')
    expect.truthy(service:selected(target), 'the unlocked panel joins the group while input locked')
    state.panel:setGrabbable(false)
    state.fixture:step()
    expect.equal(state.panel:find(path), nil, 'a panel that is no longer movable has no toggle')
    state.fixture:close()
  end
)

test('pinch and fingertip presses reach the toolkit selection toggle', function()
  local state = fixture.boot { standard = true, width = 0.2, height = 0.2, plugins = { selectionPlugin.definition } }
  local c = assert(state.components)
  local service = assert(state.fixture.session:observe(selection.capability).service)
  fixture.show(state, c.Panel { title = 'Movable' })
  local target = assert(service:forSurface(assert(state.panel:surface())))
  local path = 'header/band/selection/face'
  local runner = state.fixture
  runner.native.events.controllers.right.skeleton = {}
  fixture.click(state, path)
  expect.truthy(service:selected(target), 'a pinch selects the panel')
  runner:step()
  local pose = assert(state.panel:find(path)):pose()
  for _, depth in { 0.06, 0.02, 0.008, -0.003, -0.005, 0.004 } do
    runner.native.events.pokePoses['hand/right/poke'] = vector.create(pose:mul(0, 0, depth))
    runner:step()
  end
  expect.falsy(service:selected(target), 'a fingertip removes the panel')
  runner:close()
end)

return test
