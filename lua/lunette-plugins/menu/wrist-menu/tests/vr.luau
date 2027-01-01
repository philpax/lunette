local testing = require '@testing'
local adapter = require '@lunette-plugin/adapter'
local interaction = require '@lunette-contracts/interaction'
local menu = require '@lunette-contracts/menu'
local selection = require '@lunette-contracts/selection'
local selectionPlugin = require '@lunette-plugins/manipulation/selection'
local uiComponents = require '@lunette-contracts/ui-components'
local uiHost = require '@lunette-contracts/ui-host'
local vrUi = require '@testing/vr-ui'
local uiPanels = require '@testing/ui-panels'
local wristMenu = require '@testing/wrist-menu'
local hostFixture = require '@testing/ui-host'
local battery = require '../private/battery'
local store = require '@lunette-plugins/session/workspace-frame-store'
local expect = testing.expect
local test = testing.suite()

type Config = testing.ConfiguredInput<typeof(require('../').define)>
type Environment = {
  running: vrUi.Fixture,
  panels: uiPanels.Recorder,
  hand: vrUi.Hand,
  pointer: vrUi.Hand,
  owner: adapter.Context,
  menu: menu.Service,
}
type ActionOptions = { label: string?, selected: boolean?, group: string? }
type Action = { calls: number, registration: menu.Registration }

local PANEL, LIST = wristMenu.PANEL, wristMenu.LIST

local function boot(
  config: Config?,
  placed: { [string]: any }?,
  saves: { { [string]: unknown } }?,
  frame: Mat4?
): Environment
  local panels = uiPanels.new()
  local native = testing.native()
  if frame then
    store.write(frame, store.EYE_HEIGHT)
  end
  local running = vrUi.boot({
    'frame',
    'surfaces',
    'drops',
    'focus',
    'interaction',
    'desktop/grab',
    'theme',
    'laser',
    'keyboard',
    'desktop/pointing',
    panels.entry,
    'ui-standard',
    'menu',
    {
      id = 'desktop/placement-memory',
      definition = require('@lunette-plugins/layout/placement-memory').definition,
      config = { placed = placed or {} },
    },
    { id = 'desktop/menu', definition = require('../').definition, config = config or {} },
  }, {
    native = native,
    save = function(_id: string, changes: { [string]: unknown }): ()
      if saves then
        table.insert(saves, changes)
      end
    end,
  })
  local env: Environment = { running = running, panels = panels } :: any
  env.hand = config and config.hand or 'left'
  env.pointer = if env.hand == 'left' then 'right' else 'left'
  running:pose(env.hand, wristMenu.facingPose())
  running:tracked(env.hand, true)
  running:step()
  running.session:use(adapter.define {
    name = 'testing/actions',
    requires = { menu.capability },
    init = function(context: adapter.Context)
      env.owner, env.menu = context, context:require(menu.capability)
    end,
  })
  running:step()
  return env
end

local function register(env: Environment, id: string, options: ActionOptions): Action
  local action: Action = { calls = 0 } :: any
  action.registration = env.menu:register(env.owner, {
    id = id,
    label = options.label or id,
    group = options.group or 'Session',
    selected = options.selected,
    run = function()
      action.calls += 1
    end,
  })
  return action
end

-- Clicks a node on the gauntlet.
local function click(env: Environment, path: string)
  env.panels:click(env.running, PANEL, path, env.pointer)
end

-- Clicks a node on the list.
local function pick(env: Environment, path: string)
  env.panels:click(env.running, LIST, path, env.pointer)
end

-- Whether the host reports a panel of the menu, the gauntlet by default, as visible.
local function shown(env: Environment, name: string?): boolean
  local host = assert(env.running.session:observe(uiHost.capability).service)
  for _, registration in host:inspect().registrations do
    if registration.name == (name or PANEL) and registration.live then
      return registration.details.visible == true
    end
  end
  return false
end

-- Whether a pointer holds a surface.
local function grabbing(env: Environment): boolean
  local pointers = assert(env.running.session:observe(interaction.capability).service)
  for _, registration in pointers:inspect().registrations do
    if registration.kind == 'pointer' and registration.details.session == true then
      return true
    end
  end
  return false
end

local function size(env: Environment, name: string?): (number, number)
  return assert(env.panels:panel(name or PANEL)):size()
end

-- A panel of the menu's position in the world, the gauntlet by default.
local function position(env: Environment, name: string?): vector
  return vector.pack(assert(env.panels:panel(name or PANEL)):pose():getPosition())
end

test('the wrist button opens a list of live actions that run when clicked, and Close puts it away', function()
  local env = boot()
  local draft = register(env, 'session/draft', { label = 'Draft', selected = true })
  expect.near((size(env)), 0.0575, 1e-6, 'the gauntlet is a wrist button')
  expect.falsy(shown(env, LIST), 'the list starts put away')
  click(env, 'open')
  expect.truthy(shown(env, LIST), 'the button opens the list')
  local width, height = size(env, LIST)
  expect.near(width, 0.32, 1e-6, 'at the expanded width')
  expect.near(height, 0.4, 1e-6, 'and at the expanded height')
  expect.truthy(shown(env), 'the gauntlet stays on the wrist')
  expect.equal(assert(env.panels:node(PANEL, 'open')).props.variant, 'selected', 'its button shows the list is open')
  local row = assert(env.panels:node(LIST, wristMenu.row 'session/draft'), 'an action has a row keyed by its id')
  expect.equal(row.props.title, 'Draft', 'the row shows the label')
  local heading = assert(env.panels:node(LIST, 'actions/%00Session'), 'the group has a heading above its actions')
  expect.equal(heading.props.text, 'SESSION', 'the heading names the group')
  expect.equal(row.props.selected, true, 'the row shows the selected state')
  pick(env, wristMenu.row 'session/draft')
  pick(env, wristMenu.row 'session/draft')
  expect.equal(draft.calls, 2, 'a row runs each time it is clicked')

  local later = register(env, 'later', {})
  draft.registration:update { enabled = false }
  env.running:step()
  expect.truthy(env.panels:node(LIST, wristMenu.row 'later'), 'a new action appears in the open list')
  row = assert(env.panels:node(LIST, wristMenu.row 'session/draft'))
  expect.equal(row.props.trailing, 'Unavailable', 'a disabled action says so')
  expect.equal(row.props.onActivate, nil, 'a disabled action takes no input')
  pick(env, wristMenu.row 'session/draft')
  expect.equal(draft.calls, 2, 'clicking a disabled action does not run it')
  later.registration:dispose()
  env.running:step()
  expect.equal(env.panels:node(LIST, wristMenu.row 'later'), nil, 'a removed action leaves the list')

  pick(env, 'header/band/close')
  expect.falsy(shown(env, LIST), 'Close puts the list away')
  expect.truthy(shown(env), 'and leaves the gauntlet')
  click(env, 'open')
  click(env, 'open')
  expect.falsy(shown(env, LIST), 'the menu button closes an open list too')
  env.running:close()
end)

test('disabled reasons render in the list and shortcuts, then clear when availability returns', function()
  local env = boot { shortcuts = { 'recenter' } }
  local action = register(env, 'recenter', { label = 'Recenter playspace' })
  action.registration:update { disabledReason = 'Head tracking is unavailable.' }
  click(env, 'open')
  local row = assert(env.panels:node(LIST, wristMenu.row 'recenter'))
  expect.equal(row.props.disabledReason, 'Head tracking is unavailable.')
  expect.equal(row.props.onActivate, nil)
  expect.equal(assert(env.panels:node(PANEL, 'shortcuts/recenter')).props.disabledReason, row.props.disabledReason)
  pick(env, wristMenu.row 'recenter')
  expect.equal(action.calls, 0)
  action.registration:update { disabledReason = false }
  env.running:step()
  row = assert(env.panels:node(LIST, wristMenu.row 'recenter'))
  expect.equal(row.props.disabledReason, nil, 'the reason disappears on recovery')
  pick(env, wristMenu.row 'recenter')
  expect.equal(action.calls, 1)
  env.running:close()
end)

test(
  'a shortcut to the recenter action under its earlier id shows the action, and only saved ids are rewritten',
  function()
    local saves: { { [string]: unknown } } = {}
    local env = boot({ shortcuts = { 'desktop/playspace/recenter', 'other' } }, nil, saves)
    register(env, 'workspace-frame/recenter', { label = 'Recenter' })
    env.running:step()
    local key = 'shortcuts/' .. uiHost.keyOf 'workspace-frame/recenter'
    expect.truthy(env.panels:node(PANEL, key), 'the configured shortcut shows the action')
    for _, changes in saves do
      expect.equal(changes.shortcuts, nil, 'a configured earlier id is mapped when read, not saved')
    end
    env.running:close()
    local migrate = assert(require('../').definition.migrateSaved)
    local rewritten = assert(migrate { shortcuts = { 'desktop/playspace/recenter', 'other' }, open = true })
    expect.equal(table.concat(rewritten.shortcuts :: { string }, ' '), 'workspace-frame/recenter other', 'in order')
    expect.equal(rewritten.open, true, 'other saved fields stay')
    expect.equal(migrate { shortcuts = { 'other' } }, nil, 'saved shortcuts without the earlier id are left alone')
  end
)

test('the gauntlet is posed in the workspace frame, so it stays on the tracked wrist in any frame', function()
  local wrist = lovr.math.newMat4():translate(0.2, 1.1, -0.3):rotate(0.6, 0, 1, 0)
  local function runtimePose(frame: Mat4?): { number }
    local env = boot(nil, nil, nil, frame)
    env.running:pose(env.hand, wrist)
    env.running:step()
    local pose = lovr.math.newMat4(frame or lovr.math.mat4()):mul(assert(env.panels:panel(PANEL)):pose())
    env.running:close()
    return { pose:unpack(true) }
  end
  local default = runtimePose(nil)
  local turned = lovr.math.newMat4():translate(2, 0.3, -1):rotate(math.pi / 2, 0, 1, 0):rotate(1.2, 1, 0, 0)
  for index, value in runtimePose(turned) do
    expect.near(value, default[index], 1e-5, `component {index} of the gauntlet's runtime pose`)
  end
end)

test('a list longer than the menu scrolls to reach its last action', function()
  local env = boot()
  local actions: { Action } = {}
  for index = 1, 20 do
    actions[index] = register(env, `action-{index}`, {})
  end
  click(env, 'open')
  local last = assert(env.panels:node(LIST, wristMenu.row 'action-20'))
  local box = assert(env.panels:node(LIST, 'actions')).parent
  while box and box.kind ~= 'lunette/scroll-view' do
    box = box.parent
  end
  local scroller = assert(box, 'the list scrolls')
  local _, contentHeight = scroller:contentSize()
  expect.truthy(contentHeight > scroller.bounds.height, 'the rows overflow the menu')
  expect.truthy(last:panelBounds().y > select(2, size(env, LIST)), 'the last row starts hidden')
  pick(env, wristMenu.row 'action-20')
  expect.equal(actions[20].calls, 1, 'the thumbstick scrolls the last action into reach')
  env.running:close()
end)

test('a ray moving from one button to the next ticks', function()
  local env = boot()
  local running = env.running
  register(env, 'one', {})
  register(env, 'two', {})
  click(env, 'open')
  local function aim(id: string): ()
    running:aim(hostFixture.nodeGeometry(assert(env.panels:node(LIST, wristMenu.row(id)))), 0.5, 0.5, env.pointer)
    running:step()
  end
  aim 'one'
  aim 'one'
  local before = running.native.events.haptics or 0
  aim 'one'
  expect.equal(running.native.events.haptics or 0, before, 'resting on a button is silent')
  aim 'two'
  expect.equal(running.native.events.haptics, before + 1, 'reaching the next one ticks once')
  running:close()
end)

test('the date sits under the time', function()
  local env = boot()
  local closed = assert(env.panels:node(PANEL, 'time'), 'the time is shown under the closed button')
  expect.truthy(string.match(closed.props.text, '^%d%d:%d%d:%d%d$'), 'the time reads as hh:mm:ss')
  local date = assert(env.panels:node(PANEL, 'date'), 'the date is shown')
  expect.truthy(string.match(date.props.text, '^%a+ %d%d %a+$'), 'it reads as a weekday, day, and month')
  local time = closed:panelBounds()
  expect.near(date:panelBounds().y, time.y + time.height, 1e-6, 'directly under the time')
  expect.truthy(date:panelBounds().height < time.height, 'and smaller')
  env.running:close()
end)

test('an open menu with no actions says so and shows the time of day in its header', function()
  local env = boot()
  click(env, 'open')
  local empty = assert(env.panels:node(LIST, 'empty'), 'the open menu explains that it is empty')
  expect.equal(empty.props.text, 'No actions are registered.')
  local header = assert(env.panels:node(LIST, 'header/band/detail'), 'the open header shows the time')
  expect.truthy(string.match(header.props.text, '^%d%d:%d%d:%d%d$'), 'the header time reads as hh:mm:ss')
  env.running:close()
end)

test('meters below the gauntlet show the batteries of devices that report one', function()
  local METERS = 'desktop/menu/batteries'
  local env = boot()
  expect.falsy(shown(env, METERS), 'no meters without a battery')
  env.running.native.events.batteries = { ['hand/left'] = 0.9, ['hand/right'] = 0.15 }
  env.running:step(battery.INTERVAL / 2)
  env.running:step()
  expect.falsy(shown(env, METERS), 'batteries are read once per interval, not on every frame')
  env.running:step(battery.INTERVAL)
  env.running:step()
  expect.truthy(shown(env, METERS), 'a reported battery shows the meters')
  local left = assert(env.panels:node(METERS, 'L'))
  expect.equal(assert(env.panels:node(METERS, 'L/text')).props.text, 'L 90%', 'the percentage is over the bar')
  expect.equal(left.props.level, 0.9, 'which is filled to it')
  expect.equal(assert(env.panels:node(METERS, 'R')).props.color, 'danger', 'a low battery stands out')
  local gauntlet = assert(env.panels:panel(PANEL))
  local at = position(env, METERS)
  local offset = vector.pack(lovr.math.mat4(gauntlet:pose()):invert():mul(at.x, at.y, at.z))
  expect.near(offset.x, 0, 1e-6, 'centred on the gauntlet')
  expect.truthy(offset.y < -0.05, 'below it')
  env.running:tracked(env.hand, false)
  env.running:step()
  expect.falsy(shown(env, METERS), 'losing the wrist hides them')
  env.running:close()
end)

test('two icon shortcuts fit side by side within a widened gauntlet', function()
  local env = boot { shortcuts = { 'one', 'two' } }
  for _, id in { 'one', 'two' } do
    register(env, id, {}).registration:update { icon = '<svg xmlns="http://www.w3.org/2000/svg"/>' }
  end
  env.running:step()
  env.running:step()
  local first = assert(env.panels:node(PANEL, 'shortcuts/one')):panelBounds()
  local second = assert(env.panels:node(PANEL, 'shortcuts/two')):panelBounds()
  expect.truthy(first.x + first.width <= second.x, 'the buttons do not overlap')
  expect.truthy(second.x + second.width <= (size(env)), 'and stay on the gauntlet')
  expect.truthy((size(env)) < 0.07, 'which stays narrow')
  env.running:close()
end)

test('losing the wrist hides the menu and closes the list', function()
  local env = boot()
  click(env, 'open')
  env.running:tracked(env.hand, false)
  env.running:step()
  expect.falsy(shown(env), 'an untracked wrist hides the gauntlet')
  expect.falsy(shown(env, LIST), 'and the list on it')
  env.running:tracked(env.hand, true)
  env.running:step()
  env.running:step()
  expect.truthy(shown(env), 'the tracked wrist shows the gauntlet again')
  expect.falsy(shown(env, LIST), 'the list does not reopen')
  env.running:close()
end)

-- Drags the open menu by the empty part of its header with the pointing hand's trigger, `dx` metres to the right.
local function dragHeader(env: Environment, dx: number): ()
  local running = env.running
  local function spacer(): any
    return hostFixture.nodeGeometry(assert(env.panels:node(LIST, 'header/band/spacer')))
  end
  -- Aims twice, because the opened menu lays out again on the wrist after the first frame.
  running:aim(spacer(), 0.5, 0.5, env.pointer)
  running:step()
  local geometry = spacer()
  running:aim(geometry, 0.5, 0.5, env.pointer)
  running:step()
  running:button(env.pointer, 'trigger', true)
  running:step()
  for step = 1, 4 do
    running:aim(geometry, 0.5 + dx * step / 4, 0.5, env.pointer)
    running:step()
  end
  running:button(env.pointer, 'trigger', false)
  running:step()
end

test('a controller that is switched off takes the menu away, though the runtime still reports its last pose', function()
  local env = boot()
  local controllers = env.running.native.events.controllers
  click(env, 'open')
  for _ = 1, 40 do
    env.running:step(0.05)
  end
  expect.truthy(shown(env) and shown(env, LIST), 'a controller that lies still keeps it')
  controllers[env.hand].silent = true
  for _ = 1, 10 do
    env.running:step(0.05)
  end
  expect.truthy(shown(env), 'a few missed samples do not count')
  for _ = 1, 15 do
    env.running:step(0.05)
  end
  expect.falsy(shown(env) or shown(env, LIST), 'the gauntlet and its list go')
  controllers[env.hand].silent = false
  env.running:step()
  env.running:step()
  expect.truthy(shown(env), 'and the gauntlet is back when the controller is')
  env.running:close()
end)

test('the open list sits to the right of the gauntlet, as if expanded out of it', function()
  local env = boot()
  click(env, 'open')
  env.running:step()
  local gauntlet = assert(env.panels:panel(PANEL))
  local at = position(env, LIST)
  local offset = vector.pack(lovr.math.mat4(gauntlet:pose()):invert():mul(at.x, at.y, at.z))
  local gauntletWidth, listWidth = size(env), size(env, LIST)
  local gap = offset.x - listWidth / 2 - gauntletWidth / 2
  expect.truthy(gap >= 0 and gap < 0.05, 'beside its right edge, clear of it')
  expect.near(offset.y, 0, 1e-6, 'level with its centre')
  env.running:close()
end)

test('dragging the open list by its header tears it off the wrist until it is closed', function()
  local saves: { { [string]: unknown } } = {}
  -- The last of the menu's own saves. Placement memory saves the drop.
  local function saved(): (unknown, unknown)
    for index = #saves, 1, -1 do
      if saves[index].open ~= nil then
        return saves[index].open, saves[index].detached
      end
    end
    return nil, nil
  end
  local env = boot(nil, nil, saves)
  local action = register(env, 'session/draft', { label = 'Draft' })
  click(env, 'open')
  env.running:step()
  local wrist = position(env, LIST)
  dragHeader(env, 0.2)
  local torn = position(env, LIST)
  -- The wrist turns the list, so the drag along its width moves it by that distance in the world.
  expect.near(vector.magnitude(torn - wrist), 0.2, 0.01, 'the list follows the drag')
  env.running:pose(env.hand, lovr.math.newMat4():translate(0.4, 1.1, -0.4))
  env.running:step()
  expect.near(vector.magnitude(position(env, LIST) - torn), 0, 1e-6, 'the torn-off list stays where it was left')
  env.running:tracked(env.hand, false)
  env.running:step()
  expect.truthy(shown(env, LIST), 'the torn-off list stays shown without the wrist')
  local open, detached = saved()
  expect.truthy(open and detached, 'it is saved as open and torn off, so the next start brings it back')
  pick(env, wristMenu.row 'session/draft')
  expect.equal(action.calls, 1, 'the torn-off list still runs actions')
  env.running:pose(env.hand, wristMenu.facingPose())
  env.running:tracked(env.hand, true)
  env.running:step()
  pick(env, 'header/band/close')
  expect.falsy(shown(env, LIST), 'closing puts the list away')
  env.running:step()
  open, detached = saved()
  expect.falsy(open or detached, 'and is saved')
  click(env, 'open')
  env.running:step()
  expect.truthy(vector.magnitude(position(env, LIST) - torn) > 0.1, 'and it opens beside the gauntlet again')
  env.running:close()
end)

test('the closed wrist button cannot be grabbed off the wrist, but the open list can', function()
  local env = boot()
  local running = env.running
  -- Grips the node with the pointing hand, aiming twice because a panel can follow its wrist between frames.
  local function grip(path: string, name: string): ()
    for _ = 1, 2 do
      running:aim(hostFixture.nodeGeometry(assert(env.panels:node(name, path))), 0.5, 0.5, env.pointer)
      running:step()
    end
    running:button(env.pointer, 'grip', true)
    running:step()
  end
  local function release(): ()
    running:button(env.pointer, 'grip', false)
    running:step()
  end
  grip('open', PANEL)
  expect.falsy(grabbing(env), 'a grip on the closed button grabs nothing')
  release()
  click(env, 'open')
  grip('header/band/spacer', LIST)
  expect.truthy(grabbing(env), 'a grip on the open list grabs it')
  release()
  env.running:close()
end)

test('the menu fades and takes no presses while its wrist turns it away from the head', function()
  local env = boot()
  expect.truthy(env.panels:pressable(PANEL), 'a menu facing the head can be pressed')
  -- A half turn of the wrist faces the menu away from the head.
  env.running:pose(env.hand, wristMenu.facingPose():rotate(math.pi, 0, 1, 0))
  for _ = 1, 60 do
    if not env.panels:pressable(PANEL) then
      break
    end
    env.running:step()
  end
  expect.falsy(env.panels:pressable(PANEL), 'a menu turned away cannot be pressed')
  expect.truthy(shown(env), 'it stays shown while it fades')
  click(env, 'open')
  expect.falsy(shown(env, LIST), 'a press at the faded button does not open the list')
  wristMenu.open(env.running, env.panels, env.pointer)
  expect.truthy(shown(env, LIST), 'turning the wrist back lets the button open the list')
  env.running:close()
end)

test('a list left torn off returns torn off, where placement memory saved it', function()
  local env = boot({ open = true, detached = true }, {
    ['desktop/menu'] = { position = vector.create(0.4, 1.3, -0.9), rotation = { 0, 0, 1, 0 } },
  })
  expect.truthy(shown(env, LIST), 'the list is open')
  expect.near(vector.magnitude(position(env, LIST) - vector.pack(0.4, 1.3, -0.9)), 0, 1e-6, 'at the saved placement')
  env.running:tracked(env.hand, false)
  env.running:step()
  expect.truthy(shown(env, LIST), 'a torn-off list stays shown without the wrist')
  env.running:close()
end)

-- Where the gauntlet sits in its wrist's own frame.
local function onWrist(env: Environment, hand: vrUi.Hand): vector
  local wrist = lovr.math.mat4(env.running.native.events.controllers[hand].pose):invert()
  local at = position(env)
  return vector.pack(wrist:mul(at.x, at.y, at.z))
end

test('the configured hand, size, and offset apply, and a press pulses the pointing hand', function()
  local offset = vector.pack(0.2, -0.3, 0.4)
  local env = boot { hand = 'right', size = 0.2, offset = offset }
  expect.near((size(env)), 0.1, 1e-6, 'the size')
  local placed = onWrist(env, 'right')
  env.running:pose('right', lovr.math.newMat4():translate(0.3, 1.2, -0.5):rotate(0.4, 0, 1, 0))
  env.running:step()
  expect.near(vector.magnitude(onWrist(env, 'right') - placed), 0, 1e-5, 'it follows the right wrist')
  click(env, 'open')
  expect.equal(env.running.native.events.haptic.device, 'hand/left', 'the pulse goes to the pointing hand')
  env.running:close()
  -- The frame provider is one per state, so the comparison boots after the first session closes.
  local bare = boot { hand = 'right', size = 0.2, offset = vector.pack(0, 0, 0) }
  local unshifted = onWrist(bare, 'right')
  bare.running:close()
  expect.near(vector.magnitude(placed - unshifted - offset), 0, 1e-5, 'the offset moves it within the wrist frame')
end)

test('wrist actions select all and none and leave Select panels mode without clearing membership', function()
  local env = boot()
  local provider = env.running.session:use(selectionPlugin.definition)
  local service = assert(env.running.session:observe(selection.capability).service)
  local host = env.running.session:observe(uiHost.capability)
  local c = assert(env.running.session:observe(uiComponents.capability).service)
  local world = assert(host.service):newPanel(assert(host.context), {
    name = 'selectable-world',
    pose = lovr.math.newMat4():translate(-0.65, 1.5, -1.5),
    width = 0.3,
    height = 0.3,
  })
  local calls = 0
  world.root:bind {
    render = function(): ()
      world.root:submit(c.Panel {
        title = 'World panel',
        c.Button {
          key = 'content',
          label = 'Content',
          onActivate = function(): ()
            calls += 1
          end,
        },
      })
    end,
  }
  local name = world.name
  local target = assert(service:forSurface(assert(world:surface())))
  click(env, 'open')
  local all, none, mode = wristMenu.row 'selection/all', wristMenu.row 'selection/none', wristMenu.row 'selection/mode'
  pick(env, all)
  expect.equal(#service:targets(), 1, 'Select all ignores the wrist menu')
  expect.truthy(service:selected(target), 'Select all includes the movable world panel')
  pick(env, none)
  expect.equal(#service:targets(), 0, 'Select none clears the selection')
  pick(env, mode)
  expect.truthy(service:mode(), 'the wrist action enables Select panels mode')
  expect.truthy(assert(env.panels:node(LIST, mode)).props.selected, 'the row shows the active mode')
  env.panels:click(env.running, name, 'content')
  expect.truthy(service:selected(target), 'a trigger on the panel content selects it in mode')
  expect.equal(calls, 0, 'the panel content does not receive the trigger in mode')
  env.panels:click(env.running, name, 'header/band/selection/face')
  expect.falsy(service:selected(target), 'pressing the header in mode toggles only once')
  env.panels:click(env.running, name, 'header/band/selection/face')
  expect.truthy(service:selected(target), 'the next header press restores membership')
  pick(env, mode)
  expect.falsy(service:mode(), 'the wrist action remains usable to leave the mode')
  expect.truthy(service:selected(target), 'leaving the mode retains membership')
  env.panels:click(env.running, name, 'content')
  expect.equal(calls, 1, 'ordinary panel input resumes')
  provider:disable()
  env.running:step()
  expect.falsy(env.panels:node(LIST, mode), 'selection actions leave with the provider')
  expect.truthy(shown(env, LIST), 'the menu stays open')
  provider:enable()
  env.running:step()
  expect.falsy(assert(env.panels:node(LIST, mode)).props.selected, 'selection actions return with the new provider')
  env.running:close()
end)

return test
