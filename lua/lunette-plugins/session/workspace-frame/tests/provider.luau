-- Covers the recenter action and the lying-down toggle, the runtime recenter setting, origin changes made outside
-- lunette, and the frame's store.
local testing = require '@testing'
local lunette = require '@lunette'
local workspaceFrame = require '@lunette-contracts/workspace-frame'
local menu = require '@lunette-contracts/menu'
local store = require '@lunette-plugins/session/workspace-frame-store'
local arcConfig = require '@lunette-plugins/layout/arc/config'
local expect = testing.expect
local test = testing.suite()

local RECENTER, LYING_DOWN = 'workspace-frame/recenter', 'workspace-frame/lying-down'

-- A fake runtime. `moves` gives the head's pose in the runtime space a recenter moves to.
type Runtime = { status: string, calls: number, failure: string?, moves: ((Mat4) -> Mat4)? }
type Environment = {
  session: testing.Session,
  native: testing.Native,
  runtime: Runtime,
  frames: workspaceFrame.Service,
  actions: menu.Service,
  changes: { string },
  saves: { { [string]: unknown } },
}

-- A head at (1, 1.6, -2), turned a quarter turn left and pitched up a little.
local HEAD = lovr.math.newMat4():translate(1, 1.6, -2):rotate(math.pi / 2, 0, 1, 0):rotate(0.3, 1, 0, 0)

local function boot(status: string, config: { [string]: unknown }?, previous: testing.Native?): Environment
  local native = previous or testing.native()
  if not previous then
    native.events.headPose:set(HEAD)
  end
  local runtime: Runtime = { status = status, calls = 0 }
  lovr.headset.getRecenterStatus = function(): string
    return runtime.status
  end
  lovr.headset.recenter = function(): boolean
    runtime.calls += 1
    if runtime.failure then
      error(runtime.failure, 0)
    end
    local moves = runtime.moves
    if moves then
      native.events.headPose:set(moves(native.events.headPose))
      native.events.headTracked = false
    end
    return true
  end
  local saves: { { [string]: unknown } } = {}
  local session = testing.boot({
    'frame',
    'menu',
    { id = 'workspace-frame', definition = require('../').definition, config = config or {} },
  }, {
    native = native,
    save = function(_id: string, changes: { [string]: unknown }): ()
      table.insert(saves, changes)
    end,
  })
  local observed = session:observe(workspaceFrame.capability)
  local changes: { string } = {}
  local frames = assert(observed.service)
  frames:onChange(assert(observed.context), {
    run = function(change: workspaceFrame.Change): ()
      table.insert(changes, change.kind)
    end,
  })
  return {
    session = session,
    native = native,
    runtime = runtime,
    frames = frames,
    actions = assert(session:observe(menu.capability).service),
    changes = changes,
    saves = saves,
  }
end

local function action(env: Environment, id: string): menu.Descriptor
  for _, descriptor in env.actions:list() do
    if descriptor.id == id then
      return descriptor
    end
  end
  error(`no action {id}`)
end

local function recenter(env: Environment): ()
  expect.equal(env.actions:invoke(RECENTER).kind, 'invoked', 'the recenter action runs')
  expect.equal(#env.changes, 0, 'the pointer that invoked it finishes in the old frame')
  env.session:update()
end

-- Recenters with the lying-down setting on, whose countdown runs out before the head is sampled.
local function recenterLying(env: Environment): ()
  recenter(env)
  expect.equal(#env.changes, 0, 'the frame waits for the countdown')
  env.session:update(3)
end

local function same(actual: Mat4, expected: Mat4, label: string, tolerance: number?): ()
  local wanted = { expected:unpack(true) }
  for index, value in { actual:unpack(true) } do
    expect.near(value, wanted[index], tolerance or 1e-5, `{label}, component {index}`)
  end
end

-- Where a frame point lands in runtime space.
local function landing(frame: Mat4, point: vector): vector
  local x, y, z = frame:mul(point.x, point.y, point.z, 1)
  return vector.pack(x, y, z)
end

-- The runtime point a metre along the head's view.
local function ahead(head: Mat4): vector
  local x, y, z = head:mul(0, 0, -1, 1)
  return vector.pack(x, y, z)
end

local function reports(env: Environment): { string }
  local messages: { string } = {}
  for _, reported in env.native.events.reported do
    table.insert(messages, reported.message)
  end
  table.clear(env.native.events.reported)
  testing.takeReports()
  return messages
end

local GRAVITY = lovr.math.newMat4():translate(1, 0, -2):rotate(math.pi / 2, 0, 1, 0)

test('a recenter on a runtime that cannot recenter moves the frame to the head and saves it', function()
  local env = boot 'unsupported'
  same(env.frames:current(), lovr.math.newMat4(), 'the default frame without a store')
  recenter(env)
  expect.equal(env.runtime.calls, 0, 'the runtime is not asked')
  expect.equal(table.concat(env.changes, ' '), 'recenter', 'one change')
  same(env.frames:current(), GRAVITY, 'the frame at the head, its yaw, and the floor')
  local loaded = store.read()
  assert(loaded.kind == 'frame', 'the frame is saved')
  same(loaded.frame, env.frames:current(), 'the provider holds exactly what the store gives back', 0)
  expect.near(loaded.eyeHeight, 1.6, 1e-6, 'the gravity-aligned recenter measures the eye height')
  env.session:close()

  local restarted = boot('unsupported', nil, env.native)
  same(restarted.frames:current(), loaded.frame, 'a restart restores the frame', 0)
  restarted.session:close()
end)

test('a small yaw survives the store exactly, so a restarted provider is the same frame', function()
  local env = boot 'unsupported'
  env.native.events.headPose:set(lovr.math.newMat4():translate(0.2, 1.7, 0.1):rotate(0.01, 0, 1, 0))
  recenter(env)
  local held = env.frames:current()
  local fx, _, fz = held:mul(0, 0, -1, 0)
  expect.near(math.atan2(-fx, -fz), 0.01, 1e-5, 'the small yaw is kept')
  local loaded = store.read()
  assert(loaded.kind == 'frame')
  same(loaded.frame, held, 'the stored frame', 0)
  env.session:close()
end)

test('the runtime recenter moves the origin, so the gravity frame becomes the default', function()
  local env = boot 'available'
  recenter(env)
  expect.equal(env.runtime.calls, 1, 'the runtime recenters once')
  same(env.frames:current(), lovr.math.newMat4(), 'the frame relative to the new origin')
  env.session:close()

  local off = boot('available', { runtimeRecenter = false })
  recenter(off)
  expect.equal(off.runtime.calls, 0, 'the setting keeps the runtime origin')
  same(off.frames:current(), GRAVITY, 'and the frame alone moves')
  off.session:close()
end)

test('the lying-down toggle takes effect at the next recenter, and the default arc centre lands at the head', function()
  local env = boot 'unsupported'
  expect.equal(action(env, LYING_DOWN).selected, false, 'off by default')
  env.actions:invoke(LYING_DOWN)
  expect.equal(action(env, LYING_DOWN).selected, true, 'the toggle shows its state')
  expect.equal(env.saves[#env.saves].lyingDown, true, 'the setting is saved')
  expect.truthy(env.frames:lyingDown(), 'the service answers it')
  env.session:update()
  expect.equal(#env.changes, 0, 'the frame does not move until the next recenter')
  recenterLying(env)
  local frame = env.frames:current()
  local centre = arcConfig.schema.parse({}).tuning.center
  local head = vector.pack(HEAD:getPosition())
  expect.near(vector.magnitude(landing(frame, centre) - head), 0, 1e-5, 'the arc centre lands at the head')
  local up = vector.pack(frame:mul(0, 1, 0, 0))
  expect.near(vector.dot(up, vector.pack(HEAD:mul(0, 1, 0, 0))), 1, 1e-6, 'the frame takes the head orientation')
  env.session:close()
end)

test('a lying-down recenter uses the eye height the last gravity-aligned recenter measured', function()
  local env = boot 'unsupported'
  env.native.events.headPose:set(lovr.math.newMat4():translate(0, 1.8, 0))
  recenter(env)
  env.actions:invoke(LYING_DOWN)
  local lying = lovr.math.newMat4():translate(0.5, 0.4, -1):rotate(1.4, 1, 0, 0)
  env.native.events.headPose:set(lying)
  table.clear(env.changes)
  recenterLying(env)
  local landed = landing(env.frames:current(), vector.pack(0, 1.8, -1))
  expect.near(vector.magnitude(landed - ahead(lying)), 0, 1e-5, 'a point a metre ahead at eye height is on the view')
  env.session:close()
end)

test('lying down with a runtime recenter takes the frame from a fresh head sample in the new runtime space', function()
  local env = boot('available', { lyingDown = true })
  -- Looking almost straight up, where the runtime's heading and lunette's differ; this runtime turns half a radian
  -- further than lunette would.
  local lying = lovr.math.newMat4():translate(1, 0.5, -2):rotate(0.3, 0, 1, 0):rotate(math.rad(89.95), 1, 0, 0)
  env.native.events.headPose:set(lying)
  env.runtime.moves = function(head: Mat4): Mat4
    local x, _, z = head:getPosition()
    local origin = lovr.math.newMat4():translate(x, 0, z):rotate(0.8, 0, 1, 0)
    return lovr.math.newMat4(origin):invert():mul(head)
  end
  recenterLying(env)
  expect.equal(env.runtime.calls, 1, 'the runtime recenters')
  expect.equal(table.concat(env.changes, ' '), 'origin', 'the origin change cancels sessions at once')
  same(env.frames:current(), lovr.math.newMat4(), 'the frame waits for a head sample in the new space')
  expect.equal(action(env, RECENTER).enabled, false, 'the recenter is still pending')
  env.session:update()
  expect.equal(#env.changes, 1, 'nothing happens while the head is untracked')
  env.native.events.headTracked = true
  env.session:update()
  expect.equal(table.concat(env.changes, ' '), 'origin recenter', 'the fresh sample sets the frame')
  local fresh = env.native.events.headPose
  local landed = landing(env.frames:current(), vector.pack(0, 1.5, -1))
  expect.near(vector.magnitude(landed - ahead(fresh)), 0, 1e-5, 'the frame follows the view in the new space')
  expect.equal(action(env, RECENTER).enabled, true, 'the action is available again')
  local callback = assert(lovr.recenter)
  callback()
  expect.equal(#env.changes, 2, "the runtime's report of the provider's own recenter is no outside change")
  callback()
  expect.equal(env.changes[3], 'origin', 'the next report is an outside change')
  env.session:close()
end)

test('the action is unavailable while the head is untracked or a recenter is pending', function()
  local env = boot 'available'
  env.native.events.headTracked = false
  env.session:update()
  expect.equal(action(env, RECENTER).enabled, false, 'an untracked head disables recenter')
  expect.equal(env.actions:invoke(RECENTER).kind, 'unavailable')
  env.native.events.headTracked = true
  env.session:update()
  expect.equal(action(env, RECENTER).enabled, true, 'tracking returns it')
  env.actions:invoke(RECENTER)
  expect.equal(action(env, RECENTER).enabled, false, 'a pending recenter disables it')
  env.native.events.headTracked = false
  env.session:update()
  expect.equal(#env.changes, 0, 'losing the head before the input phase drops the request')
  expect.equal(env.runtime.calls, 0)
  env.session:close()
end)

test('a runtime that raises reports an origin change and leaves the frame', function()
  local env = boot 'available'
  env.runtime.failure = 'fixture recenter failed'
  recenter(env)
  local messages = reports(env)
  expect.equal(#messages, 1, 'the error reaches the frame boundary')
  expect.truthy(string.find(messages[1], 'fixture recenter failed', 1, true), messages[1])
  expect.equal(table.concat(env.changes, ' '), 'origin', 'the origin may have moved')
  same(env.frames:current(), lovr.math.newMat4(), 'the frame is unchanged')
  env.session:update()
  expect.equal(env.runtime.calls, 1, 'a failed request is not retried')
  env.session:close()
end)

test('an origin change made outside lunette is reported and leaves the frame', function()
  local env = boot 'unsupported'
  recenter(env)
  table.clear(env.changes)
  assert(lovr.recenter)()
  expect.equal(table.concat(env.changes, ' '), 'origin', 'the change')
  same(env.frames:current(), GRAVITY, 'the frame is not compensated')
  env.session:close()
end)

test('a store that cannot be written is reported through the error stream at start and at each recenter', function()
  for _, text in { 'return { version = 2, data = {} }', 'return {', 'return { version = 1, data = { position = 1 } }' } do
    local native = testing.native()
    native.events.files[store.FILE] = text
    local env = boot('unsupported', nil, native)
    local messages = reports(env)
    expect.equal(#messages, 1, 'the store is reported at start')
    expect.truthy(string.find(messages[1], store.FILE, 1, true), messages[1])
    same(env.frames:current(), lovr.math.newMat4(), 'the default frame')
    recenter(env)
    expect.equal(#reports(env), 1, 'the recenter reports that the frame is not saved')
    expect.equal(native.events.files[store.FILE], text, 'the file is left alone')
    env.session:close()
  end

  local env = boot 'unsupported'
  local saveFile = lunette.saveFile
  lunette.saveFile = function(): ()
    error('injected save failure', 0)
  end
  recenter(env)
  lunette.saveFile = saveFile
  local messages = reports(env)
  expect.equal(#messages, 1, 'a failed write is reported')
  expect.truthy(string.find(messages[1], 'injected save failure', 1, true), messages[1])
  expect.equal(table.concat(env.changes, ' '), 'recenter', 'and the frame still moves')
  env.session:close()
end)

return test
