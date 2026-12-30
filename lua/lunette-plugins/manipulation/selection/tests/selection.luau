-- Covers selection changes, eligibility, the Adjust action and binding, focus, and the selection binding context.
local testing = require '@testing'
local lunette = require '@lunette'
local interaction = require '@lunette-contracts/interaction'
local menu = require '@lunette-contracts/menu'
local surfacesContract = require '@lunette-contracts/surfaces'
local selection = require '@lunette-contracts/selection'
local focus = require '@lunette-contracts/focus'
local bindings = require '@lunette-contracts/bindings'
local plugin = require '@lunette-plugin'
local expect = testing.expect
local test = testing.suite()

type Surface = {
  dead: boolean,
  selectable: boolean?,
  onPointer: ((Surface, interaction.PointerEvent) -> ())?,
  hidden: boolean?,
  transformLocked: boolean?,
  pose: Mat4,
  width: number,
  height: number,
  raycast: (Surface, vector) -> (number?, number?, number?),
  setPose: ((Surface, Mat4) -> ())?,
  grabTarget: ((Surface) -> Surface?)?,
}

type Environment = {
  session: testing.Session,
  native: testing.Native,
  service: selection.Service,
  owner: testing.Context,
  interaction: interaction.Service,
  pointers: testing.Context,
  menus: menu.Service,
  changes: { number },
  close: () -> (),
}

local function start(): Environment
  local native = testing.native()
  local seat = lunette.newSeat { name = 'selection' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  local session = testing.boot(
    { 'frame', 'drops', 'focus', 'bindings', 'interaction', 'surfaces', 'menu', 'selection' },
    { native = native }
  )
  local observed = session:observe(selection.capability)
  local pointers = session:observe(interaction.capability)
  local env: Environment = {
    session = session,
    native = native,
    service = assert(observed.service),
    owner = assert(observed.context),
    interaction = assert(pointers.service),
    pointers = assert(pointers.context),
    menus = assert(session:observe(menu.capability).service),
    changes = { 0 },
    close = function(): ()
      seat:destroy()
      session:close()
    end,
  }
  env.service:onChanged(env.owner, {
    run = function(): ()
      env.changes[1] += 1
    end,
  })
  return env
end

-- A one-metre square facing +Z, hit where the ray's origin lies within it.
local function surface(x: number?): Surface
  local result: Surface = {
    dead = false,
    selectable = true,
    pose = lovr.math.newMat4():translate(x or 0, 0, -2),
    width = 1,
    height = 1,
  } :: any
  function result:raycast(origin: vector): (number?, number?, number?)
    local dx = origin.x - (x or 0)
    if math.abs(dx) <= 0.5 and math.abs(origin.y) <= 0.5 then
      return dx + 0.5, 0.5 - origin.y, 1
    end
    return nil, nil, nil
  end
  function result:setPose(pose: Mat4): ()
    self.pose:set(pose)
  end
  return result
end

local function target(env: Environment, given: Surface): interaction.Target
  return assert(env.interaction:targetFor(given :: any), 'a posed surface has a target')
end

-- Moves the mouse cursor's ray to x, onto whichever of the surfaces it hits.
local function drive(
  pointer: interaction.Pointer,
  surfaces: { Surface },
  x: number,
  held: boolean?,
  scroll: number?
): ()
  pointer:update({
    origin = vector.pack(x, 0, 0),
    direction = vector.pack(0, 0, -1),
    pose = lovr.math.newMat4():translate(x, 0, 0),
    buttons = { left = held },
    scrollY = scroll,
    grip = false,
    dt = 0.016,
  }, surfaces :: any)
end

local function press(env: Environment, keys: { KeyCode }): ()
  for _, key in keys do
    env.native.events.held[key] = true
    lovr.keypressed(key, 0, false)
  end
  for _, key in keys do
    env.native.events.held[key] = nil
  end
  env.session:update(0.016)
end

type Focused = { service: focus.Service, sink: lunette.Sink }

-- Focuses a window's content, as a user typing in a panel does.
local function focusWindow(env: Environment): Focused
  local observed = env.session:observe(focus.capability)
  local service = assert(observed.service)
  local sink = assert(env.native.newWindow(1).sink)
  service:register(assert(observed.context), { kind = 'native', sink = sink }):focus()
  env.session:update(0.016)
  return { service = service, sink = sink }
end

local function adjustRow(env: Environment, given: Surface): menu.PanelDescriptor?
  for _, descriptor in env.menus:listPanel(given :: any) do
    if descriptor.id == 'selection/adjust' then
      return descriptor
    end
  end
  return nil
end

test('selecting replaces the set with one target and notifies each change', function()
  local env = start()
  local first, second = target(env, surface(0)), target(env, surface(2))
  expect.equal(#env.service:targets(), 0, 'the selection starts empty')
  expect.truthy(env.service:select(first), 'a live target is selected')
  expect.truthy(env.service:selected(first))
  expect.equal(env.changes[1], 1, 'the selection notifies its change')
  expect.truthy(env.service:select(first), 'selecting the selected target again keeps it')
  expect.equal(env.changes[1], 1, 'without a change')
  expect.truthy(env.service:select(second), 'selecting another target')
  local members = env.service:targets()
  expect.equal(#members, 1, 'replaces the selection')
  expect.equal(members[1], second)
  expect.falsy(env.service:selected(first), 'so the first is no longer selected')
  expect.equal(env.changes[1], 2)
  expect.raises(function(): ()
    (members :: any)[2] = first
  end, nil, 'the answered set is a frozen copy')
  env.service:clear()
  expect.equal(#env.service:targets(), 0, 'the done action clears the selection')
  expect.equal(env.changes[1], 3)
  env.service:clear()
  expect.equal(env.changes[1], 3, 'clearing an empty selection changes nothing')
  expect.raises(function(): ()
    env.service:select(nil :: any)
  end, 'takes a target', 'select takes a target')
  env.close()
end)

test('add, remove, replace, and clear each publish one complete selection change', function()
  local env = start()
  local a, b, c = target(env, surface(0)), target(env, surface(2)), target(env, surface(4))
  expect.equal(env.service:toolTarget(), nil)
  assert(env.service:replace { a, b, c, a })
  expect.equal(env.changes[1], 1, 'replacing with several targets notifies once')
  local group = assert(env.service:toolTarget())
  expect.equal(#assert(group.members), 3, 'the tool target groups distinct members')
  expect.equal(env.service:targets()[2], b, 'members stay in selection order')
  assert(env.service:remove(b))
  expect.equal(env.changes[1], 2)
  assert(env.service:remove(a))
  expect.equal(env.service:toolTarget(), c, 'a group of one becomes the remaining target')
  expect.equal(env.changes[1], 3)
  expect.falsy(env.service:remove(a), 'removing an absent target changes nothing')
  assert(env.service:add(a))
  expect.equal(env.changes[1], 4)
  assert(env.service:add(a))
  expect.equal(env.changes[1], 4, 'adding an existing member changes nothing')
  env.service:clear()
  expect.equal(env.changes[1], 5)
  expect.equal(env.service:toolTarget(), nil)
  env.close()
end)

test('closed, hidden, and locked targets are excluded from groups', function()
  local env = start()
  local a, b, c, d = surface(0), surface(1), surface(2), surface(3)
  local first, closed, hidden, locked = target(env, a), target(env, b), target(env, c), target(env, d)
  b.dead, c.hidden, d.transformLocked = true, true, true
  assert(env.service:select(locked))
  expect.equal(env.service:toolTarget(), locked, 'a single locked target can still be selected')
  expect.falsy(env.service:add(first), 'adding to a locked single selection fails')
  assert(env.service:select(first))
  for _, invalid in { closed, hidden, locked } do
    expect.falsy(env.service:add(invalid))
    expect.falsy(env.service:replace { first, invalid })
    expect.equal(env.service:toolTarget(), first, 'a failed change leaves the selection alone')
  end
  expect.equal(env.changes[1], 2)
  b.dead, c.hidden, d.transformLocked = false, false, false
  assert(env.service:replace { first, closed, hidden, locked })
  b.dead, c.hidden, d.transformLocked = true, true, true
  env.session:update(0.016)
  expect.equal(env.service:toolTarget(), first, 'closed, hidden, and newly locked members leave')
  expect.equal(env.changes[1], 4, 'pruning several members notifies once')
  env.close()
end)

test('a target that closes or is hidden leaves the selection, and neither can be selected', function()
  local env = start()
  local closing, hiding = surface(0), surface(2)
  local closed, hidden = target(env, closing), target(env, hiding)
  env.service:select(closed)
  closing.dead = true
  env.session:update(0.016)
  expect.equal(#env.service:targets(), 0, 'closing the selected target clears the selection')
  expect.equal(env.changes[1], 2, 'and notifies')
  expect.falsy(env.service:select(closed), 'a closed target is not selected')
  env.service:select(hidden)
  hiding.hidden = true
  env.session:update(0.016)
  expect.equal(#env.service:targets(), 0, 'hiding the selected target clears the selection')
  expect.falsy(env.service:select(hidden), 'a hidden target is not selected')
  expect.equal(env.changes[1], 4)
  env.close()
end)

test('the Adjust action replaces the selection with its panel, including when already selected', function()
  local env = start()
  local first, second = surface(0), surface(2)
  local row = assert(adjustRow(env, first), 'the context menu offers Adjust for a posed panel')
  expect.equal(row.label, 'Adjust')
  expect.equal(row.group, 'Transform')
  expect.equal(env.menus:invokePanel(row.id, first :: any, row.token).kind, 'invoked')
  expect.truthy(env.service:selected(target(env, first)), 'Adjust selects the panel')
  env.menus:invokePanel(row.id, second :: any, row.token)
  expect.truthy(env.service:selected(target(env, second)), 'Adjust on another panel selects it instead')
  expect.falsy(env.service:selected(target(env, first)))
  env.menus:invokePanel(row.id, second :: any, row.token)
  expect.equal(env.service:toolTarget(), target(env, second), 'Adjust on the selected panel keeps it selected')
  local unposed = surface(4)
  unposed.setPose = nil
  expect.equal(adjustRow(env, unposed), nil, 'a surface that cannot be posed is not offered Adjust')
  env.close()
end)

test('Select all and Select none use the same enumeration regardless of the cursor', function()
  local env = start()
  local first, second, locked, hidden, essential = surface(0), surface(1), surface(2), surface(3), surface(4)
  locked.transformLocked, hidden.hidden, essential.selectable = true, true, false
  local bar = surface(5)
  bar.selectable = false
  bar.grabTarget = function(_self: Surface): Surface?
    return second
  end
  local listed = env.session:observe(surfacesContract.capability)
  assert(listed.service):offer(assert(listed.context), {
    name = 'selection-test-panels',
    list = function(): { surfacesContract.Surface }
      return { first, second, locked, hidden, essential, bar, first } :: any
    end,
  })
  press(env, { 'lgui', 'a' })
  expect.equal(#env.service:targets(), 2)
  expect.equal(env.service:targets()[1], target(env, first))
  expect.equal(env.service:forSurface(bar :: any), target(env, second), 'a titlebar stands for its panel')
  expect.equal(env.changes[1], 1, 'Select all changes selection once')
  expect.truthy(env.service:toggleReason(target(env, locked)), 'a locked target cannot join the selection')
  press(env, { 'lgui', 'lshift', 'a' })
  expect.equal(#env.service:targets(), 0)
  expect.equal(env.changes[1], 2)
  env.close()
end)

for _, kind in { 'controller', 'hand', 'mouse' } do
  test(`Select panels intercepts {kind} input until release and leaves essential panels alone`, function()
    local env = start()
    local panel, essential = surface(0), surface(2)
    essential.selectable = false
    local events: { string } = {}
    panel.onPointer = function(_self: Surface, event: interaction.PointerEvent): ()
      events[#events + 1] = 'panel ' .. event.kind
    end
    essential.onPointer = function(_self: Surface, event: interaction.PointerEvent): ()
      events[#events + 1] = 'essential ' .. event.kind
    end
    local pointer = env.interaction:newPointer(env.pointers, { kind = kind :: interaction.InteractorKind })
    local modeChanges = 0
    env.service:onModeChanged(env.owner, {
      run = function(): ()
        modeChanges += 1
      end,
    })
    env.service:setMode(true)
    drive(pointer, { panel, essential }, 0, true, 1)
    expect.equal(#env.service:targets(), 0, 'a press alone does not select')
    drive(pointer, { panel, essential }, 0, false)
    expect.equal(env.service:toolTarget(), target(env, panel))
    drive(pointer, { panel, essential }, 0, false, 1)
    expect.equal(#events, 0, 'no hover, press, release, or scroll reaches content')
    drive(pointer, { panel, essential }, 2, true)
    drive(pointer, { panel, essential }, 2, false)
    expect.truthy(table.find(events, 'essential press'))
    expect.truthy(table.find(events, 'essential release'))
    env.service:setMode(false)
    expect.equal(modeChanges, 2)
    expect.equal(env.service:toolTarget(), target(env, panel), 'leaving the mode keeps selection')
    env.close()
  end)
end

test('stopping selection during a tracked press restores delivery without leaking that press', function()
  local env = start()
  local panel = surface(0)
  local presses = 0
  panel.onPointer = function(_self: Surface, event: interaction.PointerEvent): ()
    if event.kind == 'press' then
      presses += 1
    end
  end
  local pointer = env.interaction:newPointer(env.pointers, { kind = 'hand' })
  env.service:setMode(true)
  drive(pointer, { panel }, 0, true)
  assert(env.session.instances.selection):disable()
  env.session.runtime:drain()
  expect.falsy(env.interaction:pointingSuppressed(panel :: any))
  drive(pointer, { panel }, 0, true)
  drive(pointer, { panel }, 0, false)
  expect.equal(presses, 0, 'no part of the old press reaches content')
  drive(pointer, { panel }, 0, true)
  expect.equal(presses, 1, 'the next press reaches content normally')
  assert(env.session.instances.selection):enable()
  env.session.runtime:drain()
  expect.falsy(assert(env.session:observe(selection.capability).service):mode(), 'the mode is not retained')
  env.close()
end)

test('selection takes no keyboard focus, and Escape reaches the focused content without clearing it', function()
  local env = start()
  local focused = focusWindow(env)
  local panel = surface(0)
  env.service:select(target(env, panel))
  expect.equal(focused.service:focusedSink(), focused.sink, 'selecting keeps the keyboard focus where it was')
  expect.equal(env.interaction:sessionOf(target(env, panel)), nil, 'and starts no session')
  press(env, { 'escape' })
  expect.truthy(env.service:selected(target(env, panel)), 'Escape does not clear the selection')
  expect.equal(focused.service:focusedSink(), focused.sink, 'and the content keeps its focus')
  env.close()
end)

test('the selection binding context applies to every input method while the set holds a target', function()
  local env = start()
  local probe: bindings.Registration
  env.session:use(plugin.consumer<<{}, {}>>({
    name = 'testing/selection-probe',
    requires = { bindings.capability },
    init = function(context: plugin.Context, _settings: {}): ()
      local service: bindings.Service = context:require(bindings.capability)
      probe = service:register(context, {
        name = 'probe',
        title = 'Test',
        description = 'Probes the selection context.',
        context = 'selection',
        keyboardMouse = { inputs = { { kind = 'key', controls = { 'f9' } } } },
        controllers = { inputs = { { kind = 'controller', controls = { 'thumbtap' } } } },
      })
    end,
  }).definition)
  expect.falsy(probe:applies 'keyboardMouse', 'an empty selection holds no context')
  local panel = surface(0)
  env.service:select(target(env, panel))
  expect.truthy(probe:applies 'keyboardMouse', 'a selection holds the context for the mouse and keyboard')
  expect.truthy(probe:applies 'controllers', 'and for controllers')
  panel.dead = true
  env.session:update(0.016)
  expect.falsy(probe:applies 'keyboardMouse', 'the context ends with the selection')
  env.close()
end)

return test
