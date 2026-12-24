-- Covers lua/lunette-plugins/ui/standard/private/context-menu.luau: the menu control in a titled panel's header opens
-- the panel's context menu for a controller, a hand, and the mouse; a row runs its action on the panel and closes the
-- menu; groups are separated and a disabled row states its reason; a caller can control the open state; and the
-- control shows only while a menu provider runs.

local testing = require '@testing'
local fixture = require '@testing/ui-host'
local uiHost = require '@lunette-contracts/ui-host'
local menu = require '@lunette-contracts/menu'
local interaction = require '@lunette-contracts/interaction'
local surfaces = require '@lunette-contracts/surfaces'
local expect = testing.expect
local test = testing.suite()

local CONTROL = 'header/band/menu/control'
local POPUP = 'header/band/menu/popup'

type Environment = {
  state: fixture.State,
  menus: menu.Service,
  -- The surfaces that the recording action ran on, and its registration.
  ran: { unknown },
  record: menu.Registration,
}

local function boot(withMenu: boolean?): fixture.State
  return fixture.boot {
    standard = true,
    width = 0.6,
    height = 0.5,
    plugins = if withMenu == false then nil else { require('@lunette-plugins/menu/action-registry').definition },
  }
end

local function show(state: fixture.State, props: { [string]: any }?): ()
  local c = assert(state.components)
  local given = props or {}
  fixture.show(
    state,
    c.Panel {
      title = 'Workspace',
      onClose = function() end,
      menuControl = given.menuControl,
      menuOpen = given.menuOpen,
      onMenuOpenChange = given.onMenuOpenChange,
      c.Body { key = 'body', c.Text { key = 'text', text = 'Content' } },
    }
  )
end

-- Boots the standard kinds with the menu provider and registers an action that records the surface it runs on.
local function start(): Environment
  local state = boot()
  local observed = assert(state.fixture.session):observe(menu.capability)
  local env: Environment = { state = state, menus = assert(observed.service), ran = {}, record = nil :: any }
  env.record = env.menus:registerPanelAction(assert(observed.context), {
    id = 'test/record',
    label = 'Record',
    group = 'Test',
    run = function(surface: interaction.Surface): ()
      env.ran[#env.ran + 1] = surface
    end,
  })
  show(state)
  return env
end

local function row(id: string): string
  return POPUP .. '/' .. uiHost.keyOf(id)
end

-- Presses and releases the node at the path with a pointer of the kind, along the node's inward normal.
local function press(state: fixture.State, pointer: interaction.Pointer, path: string): ()
  local node = assert(state.panel:find(path), `no node at {path}`)
  local pose = node:pose()
  local x, y, z = pose:getPosition()
  local ox, oy, oz = pose:mul(0, 0, 0.5)
  local origin = vector.create(ox, oy, oz)
  local direction = vector.normalize(vector.create(x, y, z) - origin)
  local offered = assert(state.fixture.session):observe(surfaces.capability)
  for _, pressed in { false, true, false } do
    pointer:update({
      origin = origin,
      direction = direction,
      pose = lovr.math.newMat4():translate(ox, oy, oz),
      buttons = { left = pressed },
      grip = false,
      dt = 0.016,
    }, assert(offered.service):all())
  end
  state.fixture:step()
end

test('the menu control opens the context menu and runs a row on the panel, by controller, hand, and mouse', function()
  local env = start()
  local state = env.state
  local surface = fixture.surface(state)
  local control = assert(state.panel:find(CONTROL), 'a titled panel shows the menu control')
  expect.equal(control.props.label, 'Menu', 'named Menu')
  expect.truthy(control.props.icon, 'drawn as an icon')
  local observed = assert(state.fixture.session):observe(interaction.capability)
  for _, kind in { 'controller', 'hand', 'mouse' } :: { interaction.InteractorKind } do
    local pointer = assert(observed.service):newPointer(assert(observed.context), { kind = kind })
    press(state, pointer, CONTROL)
    expect.truthy(state.panel:find(POPUP), `the control opens the menu for the {kind}`)
    expect.truthy(state.panel:find(row 'desktop/grab/face'), `which lists the contributed Face for the {kind}`)
    press(state, pointer, row 'test/record')
    expect.equal(env.ran[#env.ran], surface, `the {kind}'s row runs on the panel's surface`)
    expect.equal(state.panel:find(POPUP), nil, `and closes the menu for the {kind}`)
    pointer:destroy()
  end
  expect.equal(#env.ran, 3, 'each input method ran the action once')
  state.fixture:close()
end)

test(
  'the menu separates groups, states a disabled row its reason, and lists the actions again for a stale row',
  function()
    local env = start()
    local state = env.state
    local observed = assert(state.fixture.session):observe(menu.capability)
    local registration = env.menus:registerPanelAction(assert(observed.context), {
      id = 'test/locked',
      label = 'Locked',
      group = 'Test',
      disabledReason = function(_surface: interaction.Surface): string?
        return 'the panel is locked'
      end,
      run = function(_surface: interaction.Surface): () end,
    })
    fixture.click(state, CONTROL)
    state.fixture:step()
    local locked = assert(state.panel:find(row 'test/locked'), 'a disabled action is listed')
    expect.truthy(locked.props.disabled, 'and disabled')
    local reason = assert(state.panel:find(row 'test/locked' .. '/reason'), 'with its reason')
    expect.equal(reason.props.text, 'the panel is locked')
    expect.truthy(state.panel:find(POPUP .. '/after-Test'), 'a separator closes the Test group before Transform')
    registration:dispose()
    fixture.click(state, row 'test/record')
    state.fixture:step()
    expect.equal(#env.ran, 1, 'a live row runs')
    fixture.click(state, CONTROL)
    state.fixture:step()
    expect.truthy(state.panel:find(row 'test/record'), 'the row is listed before its action is replaced')
    env.record:dispose()
    env.menus:registerPanelAction(assert(observed.context), {
      id = 'test/record',
      label = 'Record',
      group = 'Test',
      run = function(_surface: interaction.Surface): () end,
    })
    fixture.click(state, row 'test/record')
    state.fixture:step()
    expect.equal(#env.ran, 1, 'a row whose action was replaced applies nothing')
    expect.truthy(state.panel:find(POPUP), 'and the menu stays open')
    state.fixture:close()
  end
)

test('a caller controls the open state, and hears each change the control asks for', function()
  local state = boot()
  local changes: { boolean } = {}
  show(state, {
    menuOpen = true,
    onMenuOpenChange = function(open: boolean)
      changes[#changes + 1] = open
    end,
  })
  expect.truthy(state.panel:find(POPUP), 'a caller opens the menu')
  fixture.click(state, CONTROL)
  state.fixture:step()
  expect.equal(changes[#changes], false, 'the control asks to close it')
  expect.truthy(state.panel:find(POPUP), 'and the caller keeps it open until it changes its prop')
  show(state, { menuOpen = false })
  expect.equal(state.panel:find(POPUP), nil, 'the caller closes it')
  state.fixture:close()
end)

test('the menu control shows only while a menu provider runs, and menuControl false omits it', function()
  local without = boot(false)
  show(without)
  expect.equal(without.panel:find(CONTROL), nil, 'no menu provider, no menu control')
  without.fixture:close()
  local state = boot()
  show(state, { menuControl = false })
  expect.equal(state.panel:find(CONTROL), nil, 'menuControl false omits it')
  show(state)
  local control = assert(state.panel:find(CONTROL))
  local gear = assert(state.panel:find 'header/band/settings/gear')
  expect.truthy(
    (control:pose():getPosition()) < (gear:pose():getPosition()),
    'the menu control precedes the Settings control'
  )
  state.fixture:close()
end)

return test
