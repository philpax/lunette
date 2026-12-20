-- Covers the recenter action and the lying-down toggle, the runtime recenter setting, origin changes made outside
-- lunette, and the frame's store.
local testing = require '@testing'
local workspaceFrame = require '@lunette-contracts/workspace-frame'
local menu = require '@lunette-contracts/menu'
local store = require '@lunette-plugins/session/workspace-frame-store'
local expect = testing.expect
local test = testing.suite()

local RECENTER, LYING_DOWN = 'workspace-frame/recenter', 'workspace-frame/lying-down'

type Runtime = { status: string, calls: number, failure: string? }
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
  native.events.headPose:set(HEAD)
  local runtime: Runtime = { status = status, calls = 0, failure = nil }
  lovr.headset.getRecenterStatus = function(): string
    return runtime.status
  end
  lovr.headset.recenter = function(): boolean
    runtime.calls += 1
    if runtime.failure then
      error(runtime.failure, 0)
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

local function same(actual: Mat4, expected: Mat4, label: string): ()
  local wanted = { expected:unpack(true) }
  for index, value in { actual:unpack(true) } do
    expect.near(value, wanted[index], 1e-5, `{label}, component {index}`)
  end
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
  same(loaded.frame, GRAVITY, 'the saved frame')
  env.session:close()

  local restarted = boot('unsupported', nil, env.native)
  same(restarted.frames:current(), GRAVITY, 'a restart restores the frame')
  restarted.session:close()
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

test('the lying-down toggle takes effect at the next recenter and is saved', function()
  local env = boot 'unsupported'
  expect.equal(action(env, LYING_DOWN).selected, false, 'off by default')
  env.actions:invoke(LYING_DOWN)
  expect.equal(action(env, LYING_DOWN).selected, true, 'the toggle shows its state')
  expect.equal(env.saves[#env.saves].lyingDown, true, 'the setting is saved')
  expect.truthy(env.frames:lyingDown(), 'the service answers it')
  env.session:update()
  expect.equal(#env.changes, 0, 'the frame does not move until the next recenter')
  recenter(env)
  same(env.frames:current(), HEAD, 'the frame takes the full head pose')
  env.session:close()

  local runtime = boot('available', { lyingDown = true })
  recenter(runtime)
  local expected = lovr.math.newMat4():translate(0, 1.6, 0):rotate(0.3, 1, 0, 0)
  same(runtime.frames:current(), expected, 'with a runtime recenter, only the pitch and roll stay')
  runtime.session:close()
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
  local reports = env.native.events.reported
  expect.equal(#reports, 1, 'the error reaches the frame boundary')
  expect.truthy(string.find(reports[1].message, 'fixture recenter failed', 1, true), reports[1].message)
  testing.takeReports()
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
  local callback = assert(lovr.recenter)
  callback()
  expect.equal(table.concat(env.changes, ' '), 'origin', 'the change')
  same(env.frames:current(), GRAVITY, 'the frame is not compensated')
  env.session:close()
end)

test('a newer or unreadable store is reported, read as the default frame, and never overwritten', function()
  for _, text in { 'return { version = 2, data = {} }', 'return {', 'return { version = 1, data = { position = 1 } }' } do
    local native = testing.native()
    native.events.files[store.FILE] = text
    lovr.headset.getRecenterStatus = function(): string
      return 'unsupported'
    end
    local session = testing.boot({
      'frame',
      'menu',
      { id = 'workspace-frame', definition = require('../').definition },
    }, { native = native })
    local logs = native.events.logs
    expect.truthy(string.find(logs[#logs][1], store.FILE, 1, true), 'the store is reported')
    local frames = assert(session:observe(workspaceFrame.capability).service)
    same(frames:current(), lovr.math.newMat4(), 'the default frame')
    assert(session:observe(menu.capability).service):invoke(RECENTER)
    session:update()
    expect.equal(native.events.files[store.FILE], text, 'the file is left alone')
    session:close()
  end
end)

return test
