-- Covers where an application's later window opens: in front of the window of the same process and application id that
-- holds keyboard focus, or the newest, clear of a bend and of the windows already there, over a saved arrangement and
-- under the pose that the user gave the window.
local testing = require '@testing'
local lunette = require '@lunette'
local adapter = require '@lunette-plugin/adapter'
local plugin = require '@lunette-plugin'
local focusContract = require '@lunette-contracts/focus'
local panels = require '@lunette-contracts/panels'
local rules = require '@lunette-contracts/rules'
local vocabulary = require '@lunette-contracts/vocabulary'
local origin = require '../private/origin'
local expect = testing.expect
local test = testing.suite()

local GAP = 0.15

type Environment = {
  native: testing.Native,
  owner: adapter.Context,
  panels: panels.Service,
  rules: rules.Service,
  focus: focusContract.Service,
  close: () -> (),
}

local function start(): Environment
  local native = testing.native()
  local seat = lunette.newSeat { name = 'origin' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  -- The adoption service subscribes before it enumerates the windows, as the native layer asks.
  lunette.onWindowOpened(function(_event: lunette.WindowOpenedEvent): () end)
  local session = testing.start { 'frame', 'theme', 'panels', 'focus', 'rules' }
  local env: Environment = { native = native } :: any
  session:use(adapter.define {
    name = 'origin-test',
    requires = { panels.capability, rules.capability, focusContract.capability },
    init = function(context: adapter.Context)
      env.owner = context
      env.panels = context:require(panels.capability)
      env.rules = context:require(rules.capability)
      env.focus = context:require(focusContract.capability)
    end,
  })
  session:use(plugin.consumer<<{}, {}>>({
    name = 'origin-host',
    requires = { rules.capability, panels.capability },
    init = function(context: plugin.Context, _settings: {}): ()
      origin.attach(context, GAP)
    end,
  }).definition)
  env.close = function(): ()
    seat:destroy()
    session:close()
  end
  return env
end

-- Opens a window of an application, and gives it a panel at the pose where one is given.
local function open(env: Environment, id: number, appId: string, process: testing.Process?, pose: Mat4?): testing.Window
  local window = env.native.newWindow(id, appId, process)
  table.insert(env.native.events.windows, window)
  if pose then
    env.panels:fromWindow(env.owner, window, { pose = pose, width = 0.8 })
  end
  return window
end

local function placed(env: Environment, window: testing.Window): Mat4?
  local pose = env.rules:resolve(window).pose
  return if type(pose) == 'string' then vocabulary.decodePose(pose) else pose
end

local function expectBefore(actual: Mat4?, pose: Mat4, distance: number, what: string): ()
  local wanted = lovr.math.newMat4(pose):translate(0, 0, distance)
  for index, value in { wanted:unpack(true) } do
    expect.near(({ assert(actual, what):unpack(true) })[index], value, 1e-5, `{what}, element {index}`)
  end
end

test('a later window of a running application opens in front of its first, and any other goes elsewhere', function()
  local env = start()
  local bridge, native = env.native.newProcess(1), env.native.newProcess(2)
  local pose = lovr.math.newMat4():translate(1, 1.2, -2):rotate(-0.6, 0, 1, 0):rotate(-0.2, 1, 0, 0)
  local first = open(env, 1, 'vlc', bridge, pose)
  expect.equal(placed(env, first), nil, 'the first window has no origin')
  expectBefore(placed(env, open(env, 2, 'vlc', bridge)), pose, GAP, 'the second faces as the first does')
  expect.equal(placed(env, open(env, 3, 'steam', bridge)), nil, 'another X11 application shares only the process')
  expect.equal(placed(env, open(env, 4, 'vlc', native)), nil, 'another instance shares only the application id')
  expect.equal(placed(env, open(env, 5, 'vlc')), nil, 'and nothing is known of a window without a process')
  env.close()
end)

test('the window with keyboard focus is the origin, and otherwise the newest that shows', function()
  local env = start()
  local process = env.native.newProcess(1)
  local left, right = lovr.math.newMat4():translate(-1, 1, -2), lovr.math.newMat4():translate(1, 1, -2)
  local first = open(env, 1, 'files', process, left)
  local second = open(env, 2, 'files', process, right)
  local third = open(env, 3, 'files', process)
  expectBefore(placed(env, third), right, GAP, 'the newest')
  local handle = env.focus:register(env.owner, { kind = 'native', sink = assert(first.sink) })
  handle:focus()
  expectBefore(placed(env, third), left, GAP, 'the focused one')
  handle:destroy()
  local hiding = assert(env.panels:forSource(second)):setHidden(env.owner, true)
  expectBefore(placed(env, third), left, GAP, 'not a hidden one')
  hiding:dispose()
  env.close()
end)

test('windows that open from one window do not coincide, and one clears the edges of a bent panel', function()
  local env = start()
  local process = env.native.newProcess(1)
  local pose = lovr.math.newMat4():translate(0, 1, -2)
  local first = open(env, 1, 'files', process, pose)
  local handle = env.focus:register(env.owner, { kind = 'native', sink = assert(first.sink) })
  handle:focus()
  local second = open(env, 2, 'files', process)
  env.panels:fromWindow(env.owner, second, { pose = placed(env, second), width = 0.4 })
  expectBefore(placed(env, open(env, 3, 'files', process)), pose, 2 * GAP, 'the next stands before the last')
  assert(env.panels:forSource(second)):destroy(env.owner)
  local panel = assert(env.panels:forSource(first))
  panel:setCurve(1, 0, true)
  -- A curve is the inverse of its radius, and the edges come forward by the height of the arc.
  local forward = 1 - math.cos(0.4)
  expectBefore(placed(env, open(env, 4, 'files', process)), pose, forward + GAP, 'in front of the edges')
  panel:setCurve(-1, 0, true)
  expectBefore(placed(env, open(env, 5, 'files', process)), pose, GAP, 'edges that bend away change nothing')
  env.close()
end)

test('a saved arrangement gives way to the origin, and the pose that the user gave the window does not', function()
  local env = start()
  local process = env.native.newProcess(1)
  local pose = lovr.math.newMat4():translate(0, 1, -2)
  open(env, 1, 'files', process, pose)
  local second = open(env, 2, 'files', process)
  local function source(name: string, precedence: number, x: number): plugin.Effect
    return env.rules:addSource(env.owner, {
      name = name,
      precedence = precedence,
      resolve = function(): rules.Properties
        return { pose = lovr.math.newMat4():translate(x, 0, 0) }
      end,
    })
  end
  source('saved', vocabulary.PRECEDENCE.persisted, 5)
  expectBefore(placed(env, second), pose, GAP, 'over a saved slot')
  source('kept', vocabulary.PRECEDENCE.native, 6)
  expect.near((assert(placed(env, second)):getPosition()), 6, 1e-6, 'under the kept pose')
  env.close()
end)

return test
