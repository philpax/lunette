-- Covers sessions that name the edges that they move: a resize and a scale keep the opposite edges in place, and a
-- cancellation, an undo, and a redo restore the exact size and pose, also with a client that answers late or with
-- another size. The change enters the history once, named after the size, and a pose written meanwhile wins.
local testing = require '@testing'
local lunette = require '@lunette'
local panelsContract = require '@lunette-contracts/panels'
local interaction = require '@lunette-contracts/interaction'
local history = require '@lunette-contracts/history'
local curved = require '@lunette-plugins/graphics/curved-surface'
local expect = testing.expect
local test = testing.suite()

type Environment = {
  session: testing.Session,
  native: testing.Native,
  panels: testing.Observed<panelsContract.Service>,
  interaction: testing.Observed<interaction.Service>,
  history: history.Service,
  close: () -> (),
}

-- The deadline the interaction service waits for a client to answer a request.
local DEADLINE = 1
local BENDS = { { 0, 0 }, { 0.8, 0 }, { -0.6, 0.7 } }

local function start(): Environment
  local native = testing.native()
  local seat = lunette.newSeat { name = 'anchored-sessions' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  local session = testing.boot(
    { 'frame', 'theme', 'panels', 'drops', 'focus', 'surfaces', 'interaction', 'history' },
    { native = native }
  )
  return {
    session = session,
    native = native,
    panels = session:observe(panelsContract.capability),
    interaction = session:observe(interaction.capability),
    history = assert(session:observe(history.capability).service),
    close = function(): ()
      seat:destroy()
      session:close()
    end,
  }
end

-- A window panel of 800 by 600 logical pixels at a thousand pixels a metre.
local function window(env: Environment, curve: number?, axis: number?): (panelsContract.Panel, testing.Window)
  local source = env.native.newWindow(1)
  source.width, source.height = 800, 600
  local panel = assert(env.panels.service):fromWindow(assert(env.panels.context), source, {
    pose = lovr.math.newMat4():translate(0.3, 1.2, -1.4):rotate(0.5, 0.2, 1, 0.1),
    width = 0.8,
    curve = curve,
    curveAxis = axis,
  })
  return panel, source
end

local function begin(
  env: Environment,
  panel: panelsContract.Panel,
  edges: interaction.ResizeEdges?
): interaction.SessionControl
  local service = assert(env.interaction.service)
  local target = assert(service:targetFor(panel :: any))
  return assert(service:begin(assert(env.interaction.context), { target = target, edges = edges }))
end

-- A frame passes for the panel and the interaction service to see what the client did.
local function pass(env: Environment): ()
  assert(env.panels.service):update(0.016)
  env.session:update(0.016)
end

local function answer(env: Environment, source: testing.Window, width: number, height: number): ()
  source:answer(width, height)
  pass(env)
end

-- The panel's whole state at rest: its pose, its size in metres, its content size, and its curve.
local function state(panel: panelsContract.Panel): { number }
  local result = { panel.pose:unpack(true) }
  for _, value in { panel.width, panel.height, panel.contentWidth or 0, panel.contentHeight or 0, panel.curve } do
    result[#result + 1] = value
  end
  return result
end

local function same(actual: { number }, wanted: { number }, label: string): ()
  expect.equal(#actual, #wanted, label)
  for index, value in actual do
    -- A size in metres comes from the content size and the density, so it can differ in its last place.
    if index > 16 then
      expect.near(value, wanted[index], 1e-12, `{label}: value {index}`)
    else
      expect.equal(value, wanted[index], `{label}: pose element {index}`)
    end
  end
end

local function placed(panel: panelsContract.Panel, x: number, y: number): vector
  local shape = curved.surface(panel.width, panel.height, panel.curve, panel.curveAxis)
  local px, py, pz = curved.point(shape, x * shape.width, y * shape.height)
  return vector.pack(panel.pose:mul(px, py, pz))
end

local function together(first: vector, second: vector, label: string): ()
  expect.near(vector.magnitude(first - second), 0, 1e-6, label)
end

local function reason(outcome: history.Outcome): string?
  return if outcome.kind == 'refused' then outcome.reason else nil
end

test('a resize that a late client rounds is one entry, which undo and redo restore exactly', function()
  for _, bend in BENDS do
    local env = start()
    local panel, source = window(env, bend[1], bend[2])
    local before, still = state(panel), placed(panel, 1, 1)
    local control = begin(env, panel, { horizontal = 'left', vertical = 'top' })
    for _, size in { { 850, 640 }, { 930, 660 }, { 1001, 703 } } do
      control:propose { contentSize = { width = size[1], height = size[2] } }
      pass(env)
    end
    source.width, source.height = 850, 640
    pass(env)
    together(placed(panel, 1, 1), still, 'the corner at a size on the way')
    control:commit()
    together(placed(panel, 1, 1), still, 'the corner once the drag ends')
    expect.equal(#env.history:view().entries, 0, 'the entry waits for the client')
    answer(env, source, 996, 690)
    together(placed(panel, 1, 1), still, 'the corner at the answer')
    local after = state(panel)
    local entries = env.history:view().entries
    expect.equal(#entries, 1, 'one entry')
    expect.equal(entries[1].label, 'resize Fixture window', 'which is a resize')
    for round = 1, 2 do
      expect.equal(env.history:undo().kind, 'applied', 'undo applies')
      same(state(panel), after, `undo {round} before the client answers`)
      expect.equal(reason(env.history:redo()), 'the panel is resizing', 'redo waits for the client')
      answer(env, source, 800, 600)
      same(state(panel), before, `undo {round} at rest`)
      expect.equal(env.history:redo().kind, 'applied', 'redo applies')
      same(state(panel), before, `redo {round} before the client answers`)
      answer(env, source, 996, 690)
      same(state(panel), after, `redo {round} at rest`)
    end
    env.close()
  end
end)

test('a client that refuses an undone size keeps its place with its size', function()
  local env = start()
  local panel, source = window(env)
  local control = begin(env, panel, { horizontal = 'right' })
  control:propose { contentSize = { width = 1000, height = 600 } }
  control:commit()
  answer(env, source, 1000, 600)
  local after = state(panel)
  expect.equal(env.history:undo().kind, 'applied')
  answer(env, source, 1000, 600)
  same(state(panel), after, 'neither the size nor the pose changes')
  env.close()
end)

test('a cancelled resize keeps the still corner until the client has the exact start again', function()
  for _, bend in BENDS do
    local env = start()
    local panel, source = window(env, bend[1], bend[2])
    local before, still = state(panel), placed(panel, 0, 1)
    local control = begin(env, panel, { horizontal = 'right', vertical = 'top' })
    control:propose { contentSize = { width = 1100, height = 750 } }
    source.width, source.height = 950, 660
    pass(env)
    control:propose { contentSize = { width = 1200, height = 800 } }
    control:cancel 'user'
    expect.equal(source.requests[#source.requests].width, 800, 'the cancellation asks for the start size')
    source.width, source.height = 1100, 750
    pass(env)
    together(placed(panel, 0, 1), still, 'a size that the client still had under way')
    answer(env, source, 800, 600)
    same(state(panel), before, 'at rest')
    expect.equal(#env.history:view().entries, 0, 'without an entry')
    env.close()
  end
end)

test('a scale keeps the still corner, and its cancellation, undo, and redo are exact', function()
  for _, bend in BENDS do
    local env = start()
    local panel, source = window(env, bend[1], bend[2])
    local before, still = state(panel), placed(panel, 0, 0)
    local edges: interaction.ResizeEdges = { horizontal = 'right', vertical = 'bottom' }
    local cancelled = begin(env, panel, edges)
    for _, width in { 1.1, 0.3, 2 } do
      local took = cancelled:propose { scale = width }
      together(placed(panel, 0, 0), still, `the corner at {width} m`)
      expect.near((assert(took.pose):getPosition()), (panel.pose:getPosition()), 0, 'the session reports the pose')
    end
    cancelled:cancel 'user'
    same(state(panel), before, 'the cancellation')
    local control = begin(env, panel, edges)
    control:propose { scale = 1.3 }
    control:commit()
    local after = state(panel)
    local entries = env.history:view().entries
    expect.equal(#entries, 1, 'one entry')
    expect.equal(entries[1].label, 'scale Fixture window', 'which is a scale')
    expect.equal(env.history:undo().kind, 'applied', 'undo applies')
    same(state(panel), before, 'the undo')
    expect.equal(env.history:redo().kind, 'applied', 'redo applies')
    same(state(panel), after, 'the redo')
    expect.equal(#source.requests, 0, 'and none asks the client for a size')
    env.close()
  end
end)

test('a panel that is moved while its client is late stays where it was put', function()
  local env = start()
  local panel, source = window(env)
  local control = begin(env, panel, { horizontal = 'right', vertical = 'bottom' })
  control:propose { contentSize = { width = 1000, height = 700 } }
  control:commit()
  local moved = lovr.math.newMat4():translate(-1, 1, -2)
  local grab = begin(env, panel)
  grab:propose { pose = moved }
  answer(env, source, 1000, 700)
  expect.equal(panel.contentWidth, 1000, 'the client answers during the grab')
  local wanted = { moved:unpack(true) }
  for index, element in { panel.pose:unpack(true) } do
    expect.equal(element, wanted[index], 'which holds the panel')
  end
  grab:commit()
  env.close()
end)

test('a client slower than the deadline still leaves the corner in place', function()
  local env = start()
  local panel, source = window(env)
  local still = placed(panel, 0, 0)
  local control = begin(env, panel, { horizontal = 'right', vertical = 'bottom' })
  control:propose { contentSize = { width = 1000, height = 700 } }
  control:commit()
  env.session:update(DEADLINE * 2)
  expect.falsy(panel.resizing, 'the service stopped waiting')
  answer(env, source, 1000, 700)
  expect.near(panel.width, 1, 1e-12, 'the panel follows the answer')
  together(placed(panel, 0, 0), still, 'from the corner that the drag left in place')
  env.close()
end)

test('a resize without edges, as the inspector makes, keeps the pose', function()
  local env = start()
  local panel, source = window(env)
  local before = { panel.pose:unpack(true) }
  local control = begin(env, panel)
  control:propose { contentSize = { width = 1000, height = 700 } }
  control:commit()
  answer(env, source, 1000, 700)
  for index, element in { panel.pose:unpack(true) } do
    expect.equal(element, before[index], 'the panel grows about its centre')
  end
  expect.equal(env.history:view().entries[1].changes[1].after.pose, nil, 'and records no pose')
  env.close()
end)

return test
