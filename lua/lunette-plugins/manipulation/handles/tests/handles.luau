-- Covers the handles plugin with window and monitor panels: an edge drag by controller, a corner drag by a hand's
-- pinch, and a scale drag by the mouse each start a session that the release commits, on flat, turned, and curved
-- panels; the edge or corner opposite the dragged one stays in place, whatever size the client answers, and the dragged
-- one stays under the pointer; a resize enters the history once the client answers; a frame shows and takes input only while its panel is
-- attended, including while it is selected; a frame gives way to a neighbour's content in its plane; a monitor mirror
-- offers only its scale handle; and a hidden or transform-locked panel has no frame.
local testing = require '@testing'
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local panelsContract = require '@lunette-contracts/panels'
local interaction = require '@lunette-contracts/interaction'
local history = require '@lunette-contracts/history'
local surfaces = require '@lunette-contracts/surfaces'
local focusContract = require '@lunette-contracts/focus'
local selectionContract = require '@lunette-contracts/selection'
local geometry = require '../private/geometry'
local expect = testing.expect
local test = testing.suite()

type Environment = {
  session: testing.Session,
  native: testing.Native,
  panels: panelsContract.Service,
  owner: testing.Context,
  service: interaction.Service,
  pointers: testing.Context,
  offered: surfaces.Service,
  history: history.Service,
  focus: focusContract.Service,
  focusOwner: testing.Context,
  close: () -> (),
}

-- The frame's thickness at a panel one metre from the head, at the default angle of one degree.
local BAND = math.tan(math.rad(1))
-- How far the grip's centre lies beyond the corner along each axis: the outline's thickness and the grip's radius.
local GRIP = BAND / 4 + BAND * 1.25 / 2

local function start(): Environment
  local native = testing.native()
  native.events.headPose:set(lovr.math.newMat4())
  local seat = lunette.newSeat { name = 'handles' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  local session = testing.boot({
    'frame',
    'theme',
    'panels',
    'surfaces',
    'drops',
    'focus',
    'interaction',
    'history',
    'selection',
    'desktop/handles',
  }, { native = native })
  local panels = session:observe(panelsContract.capability)
  local observed = session:observe(interaction.capability)
  local offers = session:observe(surfaces.capability)
  -- The panels are offered for pointing as the desktop renderer offers them.
  session:use(plugin.consumer<<{}, {}>>({
    name = 'testing/handles-panels',
    requires = { surfaces.capability, panelsContract.capability },
    init = function(context: plugin.Context, _settings: {}): ()
      local service: surfaces.Service = context:require(surfaces.capability)
      local registry: panelsContract.Service = context:require(panelsContract.capability)
      service:offer(context, {
        name = 'handles-panels',
        list = function(): { interaction.Surface }
          return (registry:all() :: any) :: { interaction.Surface }
        end,
      })
    end,
  }).definition)
  return {
    session = session,
    native = native,
    panels = assert(panels.service),
    owner = assert(panels.context),
    service = assert(observed.service),
    pointers = assert(observed.context),
    offered = assert(offers.service),
    history = assert(session:observe(history.capability).service),
    focus = assert(session:observe(focusContract.capability).service),
    focusOwner = assert(session:observe(focusContract.capability).context),
    close = function(): ()
      seat:destroy()
      session:close()
    end,
  }
end

-- A window of 800 by 600 logical pixels, 0.8 m wide, one metre ahead of the head, or at the given pose.
local function window(
  env: Environment,
  id: number,
  pose: Mat4?,
  curve: number?,
  axis: number?
): (panelsContract.Panel, testing.Window)
  local source = env.native.newWindow(id)
  source.width, source.height = 800, 600
  local panel = env.panels:fromWindow(env.owner, source, {
    pose = pose or lovr.math.newMat4():translate(0, 0, -1),
    width = 0.8,
    curve = curve,
    curveAxis = axis,
  })
  env.session:update(0.016)
  return panel, source
end

-- The position in the panel's own frame of a point in panel coordinates, metres from its top-left corner along its
-- plane or arc.
local function onPanel(panel: panelsContract.Panel, u: number, v: number): vector
  local shape: geometry.Shape = {
    width = panel.width,
    height = panel.height,
    curve = panel.curve,
    axis = panel.curveAxis,
    below = 0,
    band = BAND,
    resizable = true,
  }
  return geometry.place(geometry.build(shape, 4).surface, vector.create(u, v, 0))
end

-- An input whose ray runs along the panel's inward normal through a point in its own frame.
local function aim(panel: panelsContract.Panel, point: vector, pressed: boolean): interaction.Input
  local pose = panel.pose
  local ox, oy, oz = pose:mul(point.x, point.y, point.z + 1)
  local tx, ty, tz = pose:mul(point.x, point.y, point.z)
  local origin = vector.create(ox, oy, oz)
  return {
    origin = origin,
    direction = vector.normalize(vector.create(tx, ty, tz) - origin),
    pose = lovr.math.newMat4():translate(ox, oy, oz),
    buttons = { left = pressed },
    grip = false,
    dt = 0.016,
  }
end

-- Points at the panel's centre and lets a frame pass, which shows the panel's frame.
local function attend(env: Environment, pointer: interaction.Pointer, panel: panelsContract.Panel): ()
  pointer:update(aim(panel, onPanel(panel, panel.width / 2, panel.height / 2), false), env.offered:all())
  env.session:update(0.016)
end

-- Attends to the panel, hovers the point in panel coordinates, presses there, and drags by the offset along the panel.
local function drag(
  env: Environment,
  pointer: interaction.Pointer,
  panel: panelsContract.Panel,
  u: number,
  v: number,
  du: number,
  dv: number
): ()
  attend(env, pointer, panel)
  local all = env.offered:all()
  local from = onPanel(panel, u, v)
  pointer:update(aim(panel, from, false), all)
  pointer:update(aim(panel, from, true), all)
  expect.truthy(pointer.session, 'the press on the handle starts a session')
  pointer:update(aim(panel, onPanel(panel, u + du, v + dv), true), all)
end

-- The place in the workspace frame of a point in panel coordinates.
local function placed(panel: panelsContract.Panel, u: number, v: number): vector
  local point = onPanel(panel, u, v)
  local x, y, z = panel.pose:mul(point.x, point.y, point.z)
  return vector.create(x, y, z)
end

local function together(actual: vector, wanted: vector, label: string): ()
  expect.near(vector.magnitude(actual - wanted), 0, 1e-5, label)
end

-- The client answers with a size, and a frame passes for the panel and the interaction service to see it.
local function answer(env: Environment, source: testing.Window, width: number, height: number): ()
  source:answer(width, height)
  env.panels:update()
  env.session:update(0.016)
end

local function release(
  env: Environment,
  pointer: interaction.Pointer,
  panel: panelsContract.Panel,
  u: number,
  v: number
): ()
  pointer:update(aim(panel, onPanel(panel, u, v), false), env.offered:all())
end

-- The last size requested of the window.
local function requested(source: testing.Window): string
  local last = source.requests[#source.requests]
  return if last then last.width .. 'x' .. last.height else 'nothing'
end

-- How many frames the surfaces service offers.
local function frames(env: Environment): number
  local count = 0
  for _, surface in env.offered:all() do
    if surface.setPose == nil then
      count += 1
    end
  end
  return count
end

-- How many capsules and spheres a drawn frame holds.
local function drawn(env: Environment): (number, number)
  table.clear(env.native.events.draw)
  env.session:draw()
  local capsules, spheres = 0, 0
  for _, call in env.native.events.draw do
    if call[1] == 'capsule' then
      capsules += 1
    elseif call[1] == 'sphere' then
      spheres += 1
    end
  end
  return capsules, spheres
end

test(
  'a controller drag of an edge resizes one dimension, and the history records the size the client answers',
  function()
    local env = start()
    local panel, source = window(env, 1)
    local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
    local u = 0.8 + BAND / 2
    drag(env, pointer, panel, u, 0.3, 0.05, 0.02)
    expect.equal(requested(source), '850x600', 'the right edge widens by its travel at the kept density')
    release(env, pointer, panel, u + 0.05, 0.32)
    expect.falsy(pointer.session, 'the release commits')
    expect.near((panel.pose:getPosition()), 0, 0, 'the panel stays until the client answers')
    answer(env, source, 850, 600)
    expect.near(panel.width, 0.85, 1e-12, 'the panel follows the committed size at the kept density')
    expect.near((panel.pose:getPosition()), 0.025, 1e-6, 'and grows from its left edge')
    local entries = env.history:view().entries
    expect.equal(#entries, 1, 'the resize enters the history')
    expect.equal(entries[1].label, 'resize Fixture window', 'as a resize, although the panel moved with it')
    expect.equal(env.history:undo().kind, 'applied', 'undo applies the resize')
    expect.equal(requested(source), '800x600', 'and requests the earlier size')
    answer(env, source, 800, 600)
    expect.near((panel.pose:getPosition()), 0, 0, 'which returns with its place')
    env.close()
  end
)

test("a hand's pinch on a corner of a turned panel resizes both dimensions", function()
  local env = start()
  local turned = lovr.math.newMat4():rotate(0.5, 0, 1, 0):translate(0, 0, -1)
  local panel, source = window(env, 2, turned)
  local pointer = env.service:newPointer(env.pointers, { kind = 'hand' })
  local u, v = -BAND / 2, -BAND / 2
  drag(env, pointer, panel, u, v, -0.05, -0.05)
  expect.equal(requested(source), '850x650', 'the top-left corner grows both dimensions')
  release(env, pointer, panel, u - 0.05, v - 0.05)
  expect.falsy(pointer.session, 'releasing the pinch commits')
  env.close()
end)

test('an edge of a panel curved about a tilted axis follows the arc, and a drag along it resizes', function()
  local env = start()
  local turned = lovr.math.newMat4():rotate(-0.3, 0, 1, 0):translate(0, 0, -1)
  local panel, source = window(env, 3, turned, 0.8, 0.4)
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  local u, v = 0.8 + BAND / 2, 0.3
  drag(env, pointer, panel, u, v, 0.05, 0)
  local width = tonumber(string.match(requested(source), '^(%d+)')) :: number
  expect.near(width, 850, 1, 'the right edge widens by its travel along the arc')
  release(env, pointer, panel, u + 0.05, v)
  env.close()
end)

test('the edges opposite the dragged ones stay in place, and the dragged ones stay under the pointer', function()
  local band = BAND / 2
  -- Each drag's press and travel in panel coordinates, and the shares of the width and height of two points that stay.
  local drags = {
    { 0.8 + band, 0.3, 0.05, 0.02, 0, 0, 0, 1 },
    { -band, 0.3, -0.06, 0.02, 1, 0, 1, 1 },
    { 0.4, -band, 0.02, 0.07, 0, 1, 1, 1 },
    { 0.4, 0.6 + band, 0.02, -0.05, 0, 0, 1, 0 },
    { -band, -band, 0.05, 0.03, 1, 1, 1, 1 },
    { 0.8 + band, -band, 0.05, -0.03, 0, 1, 0, 1 },
    { -band, 0.6 + band, -0.05, 0.03, 1, 0, 1, 0 },
    { 0.8 + band, 0.6 - BAND * 2, 0.05, 0.03, 0, 0, 0, 0 },
  }
  local env = start()
  local turned = lovr.math.newMat4():rotate(0.4, 0.3, 1, 0.2):translate(0, 0.1, -1)
  local id = 100
  for _, bend in { { 0, 0 }, { 0.9, 0 }, { -0.7, 0 }, { 0.8, 0.6 } } do
    for index, given in drags do
      id += 1
      local label = `curve {bend[1]} about {bend[2]}, drag {index}`
      local panel, source = window(env, id, turned, bend[1], bend[2])
      local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
      local u, v, du, dv = given[1], given[2], given[3], given[4]
      local first, second = placed(panel, given[5] * 0.8, given[6] * 0.6), placed(panel, given[7] * 0.8, given[8] * 0.6)
      local aimed = placed(panel, u + du, v + dv)
      drag(env, pointer, panel, u, v, du, dv)
      local last = source.requests[#source.requests]
      answer(env, source, last.width, last.height)
      local width, height = panel.width, panel.height
      together(placed(panel, given[5] * width, given[6] * height), first, label .. ': what stays')
      together(placed(panel, given[7] * width, given[8] * height), second, label .. ': to its end')
      -- The pressed point keeps its distance from the edges that move, and stays where it was along the ones that do not.
      local edges = assert(assert(pointer.session).edges)
      local across = if edges.horizontal == 'right' then u + width - 0.8 elseif edges.horizontal then u else nil
      local down = if edges.vertical == 'bottom' then v + height - 0.6 elseif edges.vertical then v else nil
      local along = (if edges.horizontal == 'left' then width - 0.8 else 0)
      local below = (if edges.vertical == 'top' then height - 0.6 else 0)
      together(placed(panel, across or (u + du + along), down or (v + dv + below)), aimed, label .. ': the pointer')
      release(env, pointer, panel, u, v)
      panel:destroy(env.owner)
      pointer:destroy()
      env.session:update(0.016)
    end
  end
  env.close()
end)

test('a corner drag keeps the opposite corner at every size a late client commits, and past its limits', function()
  local env = start()
  local panel, source = window(env, 30, nil, 0.6)
  source.minWidth, source.minHeight = 700, 500
  local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
  local u, v = -BAND / 2, -BAND / 2
  local corner = placed(panel, 0.8, 0.6)
  drag(env, pointer, panel, u, v, 0.4, 0.4)
  expect.equal(requested(source), '700x500', 'the drag stops at the least size')
  for _, size in { { 780, 590 }, { 741, 512 }, { 700, 500 } } do
    source.width, source.height = size[1], size[2]
    env.panels:update()
    together(placed(panel, panel.width, panel.height), corner, `the corner at {size[1]} by {size[2]}`)
  end
  release(env, pointer, panel, u, v)
  answer(env, source, 704, 512)
  together(placed(panel, panel.width, panel.height), corner, 'and at the size of whole cells that it answers')
  env.close()
end)

test('a drag of the grip scales the panel and keeps its content size', function()
  local env = start()
  local panel, source = window(env, 4)
  local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
  local u, v = 0.8 + GRIP, 0.6 + GRIP
  local corner = placed(panel, 0, 0)
  local aimed = placed(panel, u + 0.4, v + 0.3)
  -- A drag away from the top-left corner by half the diagonal.
  drag(env, pointer, panel, u, v, 0.4, 0.3)
  local session = assert(pointer.session)
  expect.truthy(session.keyRouting, 'a mouse drag holds key routing')
  expect.near(panel.width, 0.8 * 1.5, 1e-6, 'the panel scales by the travel over its diagonal')
  together(placed(panel, 0, 0), corner, 'its top-left corner stays in place')
  together(placed(panel, panel.width + GRIP, panel.height + GRIP), aimed, 'and the grip stays under the pointer')
  expect.equal(#source.requests, 0, 'a scale requests no content size')
  release(env, pointer, panel, u, v)
  expect.equal(panel.contentWidth, 800, 'the content size is kept')
  local entry = env.history:view().entries[1]
  local after = entry.changes[1].after :: { [string]: unknown }
  expect.equal(after.contentSize, nil, 'a scale records no content size')
  expect.equal(entry.label, 'scale Fixture window', 'and is a scale, although the panel moved with it')
  local wide = { panel.pose:unpack(true) }
  expect.equal(env.history:undo().kind, 'applied')
  expect.equal(panel.width, 0.8, 'undo restores the width')
  together(placed(panel, 0, 0), corner, 'and the place')
  expect.near((panel.pose:getPosition()), 0, 0, 'exactly')
  expect.equal(env.history:redo().kind, 'applied')
  for index, element in { panel.pose:unpack(true) } do
    expect.equal(element, wide[index], 'and redo the scaled place, exactly')
  end
  env.close()
end)

test('a drag of the grip of a bent panel keeps its corner, its orientation, and the grip under the pointer', function()
  for _, bend in { { 0.9, 0 }, { -0.7, 0 }, { 0.8, 0.6 } } do
    local env = start()
    local panel = window(env, 31, lovr.math.newMat4():rotate(0.4, 0, 1, 0):translate(0, 0, -1), bend[1], bend[2])
    local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
    local u, v = 0.8 + GRIP, 0.6 + GRIP
    local corner = placed(panel, 0, 0)
    local before = { panel.pose:getOrientation() }
    local angle = panel.curve * panel.width
    -- A panel that scales about its corner takes the grip along the chord from there to the opposite corner.
    local reached = onPanel(panel, u, v) + (onPanel(panel, 0.8, 0.6) - onPanel(panel, 0, 0)) * 0.25
    local input = aim(panel, reached, true)
    drag(env, pointer, panel, u, v, 0, 0)
    pointer:update(input, env.offered:all())
    expect.near(panel.width, 1, 1e-5, 'the drag scales the panel by a quarter')
    expect.near(panel.curve * panel.width, angle, 1e-9, 'which keeps the angle that it turns through')
    together(placed(panel, 0, 0), corner, 'its top-left corner stays in place')
    for index, value in { panel.pose:getOrientation() } do
      expect.equal(value, before[index], 'and its orientation stays')
    end
    -- The grip's own few centimetres beside the corner do not scale, which bends their arc a little less.
    local grip = placed(panel, panel.width + GRIP, panel.height + GRIP) - input.origin
    local apart = vector.magnitude(vector.cross(grip, input.direction))
    expect.truthy(apart < 5e-4, `the grip lies {apart} m from the pointer's ray`)
    release(env, pointer, panel, u, v)
    env.close()
  end
end)

-- Holds or releases Shift on the physical keyboard.
local function shift(env: Environment, down: boolean): ()
  env.native.events.held.lshift = if down then true else nil
  if down then
    lovr.keypressed('lshift', 0, false)
  else
    lovr.keyreleased('lshift', 0)
  end
end

test(
  'a Shift drag of the grip changes how much fits and keeps the width, and undo asks for the earlier size',
  function()
    local env = start()
    local panel, source = window(env, 20)
    local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
    local u, v = 0.8 + GRIP, 0.6 + GRIP
    shift(env, true)
    drag(env, pointer, panel, u, v, 0.4, 0.3)
    expect.equal(assert(pointer.session).chosenBy, 'shift', 'the session says that Shift chose it')
    expect.equal(requested(source), '1200x900', 'the content grows by the factor that the same drag scales by')
    env.session:update(0.016)
    expect.near(panel.width, 0.8, 1e-9, 'the panel keeps its width while the client catches up')
    shift(env, false)
    release(env, pointer, panel, u, v)
    source:answer(1200, 900)
    env.panels:update()
    env.session:update(0.016)
    expect.near(panel.width, 0.8, 1e-9, 'and once it has')
    expect.near(panel.height, 0.6, 1e-9, 'in both dimensions')
    expect.equal(panel.contentWidth, 1200, 'with more content in it')
    expect.near((panel.pose:getPosition()), 0, 0, 'where it was')
    local entries = env.history:view().entries
    expect.equal(#entries, 1, 'the change enters the history')
    expect.equal(entries[1].label, 'change density of Fixture window')
    expect.equal(env.history:undo().kind, 'applied')
    expect.equal(requested(source), '800x600', 'and undo asks for the earlier size')
    source:answer(800, 600)
    env.panels:update()
    expect.near(panel.width, 0.8, 1e-9, 'at the same width')
    env.close()
  end
)

test('a Shift drag stops at the size that the client allows, and scales a mirror, whose content is fixed', function()
  local env = start()
  local panel, source = window(env, 21)
  source.maxWidth, source.maxHeight = 1000, 2000
  local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
  local u, v = 0.8 + GRIP, 0.6 + GRIP
  shift(env, true)
  drag(env, pointer, panel, u, v, 0.8, 0.6)
  expect.equal(requested(source), '1000x750', 'the proportions stay at the limit')
  release(env, pointer, panel, u, v)
  panel:destroy(env.owner)
  local monitor = env.native.newMonitor 'mirror'
  monitor.logicalWidth, monitor.logicalHeight = 1600, 1200
  local mirror =
    env.panels:fromMonitor(env.owner, monitor, { pose = lovr.math.newMat4():translate(0, 0, -1), width = 0.8 })
  env.session:update(0.016)
  drag(env, pointer, mirror, u, v, 0.4, 0.3)
  expect.near(mirror.width, 1.2, 1e-6, 'the mirror scales')
  shift(env, false)
  release(env, pointer, mirror, u, v)
  env.close()
end)

test('a drag beside the grip resizes in both dimensions, by the mouse and by a controller', function()
  for index, kind: interaction.InteractorKind in { 'mouse', 'controller' } :: { interaction.InteractorKind } do
    local env = start()
    local panel, source = window(env, 10 + index)
    local pointer = env.service:newPointer(env.pointers, { kind = kind })
    local u, v = 0.8 + BAND / 2, 0.6 - BAND * 2
    drag(env, pointer, panel, u, v, 0.05, 0.05)
    expect.equal(requested(source), '850x650', 'a larger content size with the ' .. kind)
    release(env, pointer, panel, u + 0.05, v + 0.05)
    env.close()
  end
end)

test('Escape during a mouse drag of a handle returns the panel to where it started', function()
  local env = start()
  local panel = window(env, 4)
  local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
  local offset = GRIP
  drag(env, pointer, panel, 0.8 + offset, 0.6 + offset, 0.2, 0.15)
  expect.truthy(panel.width > 0.81, 'the drag scales the panel')
  lovr.keypressed('escape', 0, false)
  expect.equal(pointer.session, nil, 'Escape ends the drag')
  expect.near(panel.width, 0.8, 1e-6, 'at the width it had')
  expect.near((panel.pose:getPosition()), 0, 0, 'and the exact place')
  expect.equal(#env.history:view().entries, 0, 'without a history entry')
  env.close()
end)

test('a frame shows and takes input only while its panel is hovered, focused, or in a session', function()
  local env = start()
  local panel, source = window(env, 5)
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  expect.equal(frames(env), 0, 'an unattended panel offers no frame')
  expect.equal((drawn(env)), 0, 'and draws none')
  attend(env, pointer, panel)
  expect.equal(frames(env), 1, 'hovering the panel offers its frame')
  local capsules, spheres = drawn(env)
  expect.equal(capsules, 4, 'a flat frame draws its four edges')
  expect.equal(spheres, 1, 'and its scale handle')
  pointer:update(aim(panel, onPanel(panel, 0.8 + BAND / 2, 0.3), false), env.offered:all())
  env.session:update(0.016)
  expect.equal(frames(env), 1, 'hovering the frame itself keeps it')
  pointer:update(aim(panel, onPanel(panel, 2, 0.3), false), env.offered:all())
  env.session:update(0.016)
  expect.equal(frames(env), 0, 'pointing away hides it')
  local handle = env.focus:register(env.focusOwner, { kind = 'native', sink = assert(source.sink) })
  handle:focus()
  env.session:update(0.016)
  expect.equal(frames(env), 1, 'a panel whose window holds keyboard focus shows its frame')
  handle:destroy()
  env.session:update(0.016)
  expect.equal(frames(env), 0, 'until focus leaves it')
  local control = assert(env.service:begin(env.pointers, { target = assert(env.service:targetFor(panel :: any)) }))
  env.session:update(0.016)
  expect.equal(frames(env), 1, 'a live session shows the frame')
  control:cancel 'user'
  env.close()
end)

test('a panel resized while nobody attends to it shows a frame of its size at once', function()
  local env = start()
  local panel = window(env, 5)
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  env.session:update(0.016)
  panel:setSize(1.6, nil)
  env.session:update(0.016)
  attend(env, pointer, panel)
  -- The frame's right edge lies beyond the panel's new width.
  pointer:update(aim(panel, onPanel(panel, 1.6 + BAND / 2, 0.6), false), env.offered:all())
  local hovered = pointer.hovered
  expect.truthy(hovered and hovered ~= panel and hovered.setPose == nil, 'the frame takes the ray at its new edge')
  env.close()
end)

test('a selected panel shows its frame until the selection clears', function()
  local env = start()
  local panel = window(env, 9)
  local selection = assert(env.session:observe(selectionContract.capability).service)
  expect.equal(frames(env), 0, 'an unattended panel offers no frame')
  expect.truthy(selection:select(assert(env.service:targetFor(panel :: any))), 'the panel is selected')
  env.session:update(0.016)
  expect.equal(frames(env), 1, 'a selected panel offers its frame')
  expect.equal((drawn(env)), 4, 'and draws it')
  selection:clear()
  env.session:update(0.016)
  expect.equal(frames(env), 0, 'clearing the selection hides it')
  env.close()
end)

test("a frame gives way to a neighbour's content in its plane", function()
  local env = start()
  local left = window(env, 6, lovr.math.newMat4():translate(-0.4, 0, -1))
  local right = window(env, 7, lovr.math.newMat4():translate(0.4, 0, -1))
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  attend(env, pointer, left)
  expect.equal(frames(env), 1, "the left panel's frame shows")
  -- The left panel's right band overlaps the right panel's left edge, where the right panel draws its content.
  local point = onPanel(right, BAND / 2, 0.3)
  local all = env.offered:all()
  pointer:update(aim(right, point, false), all)
  expect.equal(pointer.hovered, right :: any, "the neighbour's content takes the hover")
  pointer:update(aim(right, point, true), all)
  expect.falsy(pointer.session, 'and the press, which starts no resize')
  pointer:update(aim(right, point, false), all)
  env.close()
end)

test('a monitor mirror offers its scale handle and no resize handles', function()
  local env = start()
  local monitor = env.native.newMonitor 'mirror'
  monitor.logicalWidth, monitor.logicalHeight = 1600, 1200
  local panel =
    env.panels:fromMonitor(env.owner, monitor, { pose = lovr.math.newMat4():translate(0, 0, -1), width = 0.8 })
  env.session:update(0.016)
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  attend(env, pointer, panel)
  local all = env.offered:all()
  local edge = onPanel(panel, 0.8 + BAND / 2, 0.3)
  pointer:update(aim(panel, edge, false), all)
  pointer:update(aim(panel, edge, true), all)
  expect.falsy(pointer.session, 'the edge of a mirror is no handle')
  pointer:update(aim(panel, edge, false), all)
  local offset = GRIP
  drag(env, pointer, panel, 0.8 + offset, 0.6 + offset, 0.1, 0.1)
  local capsules, spheres = drawn(env)
  expect.equal(capsules, 0, 'a mirror draws no resize edges')
  expect.equal(spheres, 1, 'and draws its scale handle')
  release(env, pointer, panel, 0.9 + offset, 0.7 + offset)
  env.close()
end)

test('a hidden or transform-locked panel has no frame', function()
  local env = start()
  local panel = window(env, 8)
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  attend(env, pointer, panel)
  expect.equal(frames(env), 1, 'an attended panel has a frame')
  panel:setTransformLocked(env.owner, true)
  env.session:update(0.016)
  expect.equal(frames(env), 0, 'a transform-locked panel has none')
  panel:setTransformLocked(env.owner, false)
  local hiding = panel:setHidden(env.owner, true)
  env.session:update(0.016)
  expect.equal(frames(env), 0, 'a hidden panel has none')
  hiding:dispose()
  env.close()
end)

return test
