-- Covers relative mouse mode beside its use on the desktop: the motion, side buttons, and wheel that the host receives,
-- the cursor's return, what ends the mode, and the report when it cannot start.
local testing = require '@testing'
local scene = require './support/scene'
local expect = testing.expect
local test = testing.suite()

-- A mirror ahead of the head with captured input on it.
local function boot(): scene.Scene
  local state = scene.boot { config = { headset = true, mirrorCursor = 'lunette' } }
  scene.panel(state, 'mirror', { kind = 'monitor', at = vector.pack(0, 0, -2) })
  scene.capture(state)
  scene.move(state, 0, 0, 'capture')
  scene.frame(state)
  return state
end

local function chord(state: scene.Scene, key: KeyCode): ()
  state.native.captureKey('lgui', 'press', { super = true })
  state.native.captureKey(key, 'press', { super = true })
  state.native.captureKey(key, 'release', { super = true })
  state.native.captureKey('lgui', 'release')
  scene.frame(state)
end

-- Whether captured motion goes to the host.
local function relative(state: scene.Scene): boolean
  table.clear(state.native.events.input)
  scene.move(state, 1, 0, 'capture')
  scene.frame(state)
  return #scene.calls(state, 'moveRelative') > 0
end

test('motion, buttons, and the wheel reach the host, and the cursor returns to where the mode started', function()
  local state = boot()
  local before = assert(scene.cursor(state), 'the lunette cursor shows over the mirror')
  chord(state, 'p')
  expect.equal(scene.cursor(state), nil, 'the mode hides the cursor')
  table.clear(state.native.events.input)
  scene.move(state, 5, -3, 'capture')
  state.native.captureMouse { kind = 'press', x = 0, y = 0, button = 1 }
  state.native.captureMouse { kind = 'release', x = 0, y = 0, button = 1 }
  state.native.captureMouse { kind = 'press', x = 0, y = 0, button = 4 }
  state.native.captureMouse { kind = 'wheel', dx = 0, dy = 2 }
  scene.frame(state)
  local moved = scene.calls(state, 'moveRelative')
  expect.equal(`{#moved} {moved[1][2]} {moved[1][3]}`, '1 5 -3', 'the motion as it came')
  expect.equal(#scene.calls(state, 'pointer'), 0, 'no absolute position')
  local pressed = scene.calls(state, 'button')
  expect.equal(`{pressed[1][2]} {pressed[1][3]} {pressed[2][3]} {pressed[3][2]}`, 'left true false back', 'the buttons')
  expect.equal(scene.calls(state, 'scroll')[1][3], -20, 'two detents up')

  chord(state, 'space')
  -- The button pressed during the mode is released on the host after it.
  state.native.captureMouse { kind = 'release', x = 0, y = 0, button = 4 }
  local released = scene.calls(state, 'button')
  expect.equal(`{released[#released][2]} {released[#released][3]}`, 'back false', 'the side button')
  local after = assert(scene.cursor(state), 'the leader ends the mode')
  expect.near(vector.magnitude(after - before), 0, 1e-6, 'and the cursor shows where it started')
  scene.close(state)
end)

test(
  'a mirror that is locked, hidden, or gone ends the mode, and so do failed motion and the end of capture',
  function()
    for _, case in { 'locked', 'hidden', 'dead', 'sink', 'motion', 'capture' } do
      local state = boot()
      chord(state, 'p')
      expect.truthy(relative(state), 'the mode runs')
      local mirror = state.panels[1] :: any
      if case == 'sink' then
        mirror.source.sink.dead = true
      elseif case == 'motion' then
        state.native.events.capture.relative = { available = false, reason = 'The relative device went away.' }
        scene.move(state, 5, 0, 'capture')
        expect.equal(state.notified[1].body, 'The relative device went away.', 'the report')
        state.native.events.capture.relative = { available = true }
      elseif case == 'capture' then
        state.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'request' }
        scene.capture(state)
      else
        mirror[case] = true
      end
      scene.frame(state)
      expect.falsy(relative(state), `the {case} case ends it`)
      scene.close(state)
    end
  end
)

test('stopping the plugin releases the buttons it holds on the host', function()
  local state = boot()
  chord(state, 'p')
  state.native.captureMouse { kind = 'press', x = 0, y = 0, button = 4 }
  table.clear(state.native.events.input)
  state.running.session.instances['desktop/mouse-pointer']:disable()
  state.running.session.runtime:drain()
  local released = scene.calls(state, 'button')
  expect.equal(`{#released} {released[1][2]} {released[1][3]}`, '1 back false', 'the side button')
  scene.close(state)
end)

test('the mode reports why it cannot start, and is silent over anything but a mirror', function()
  local state = boot()
  local native = state.native
  local mirror = state.panels[1] :: any
  local sink = mirror.sink
  local function reports(prepare: () -> (), restore: () -> ()): string?
    table.clear(state.notified)
    prepare()
    chord(state, 'p')
    restore()
    expect.falsy(relative(state), 'the mode does not start')
    local first = state.notified[1]
    return if first then first.body else nil
  end
  local function answer(value: any): () -> ()
    return function(): ()
      mirror.sink = function(): any
        return value
      end
    end
  end
  local function whole(): ()
    mirror.sink, mirror.locked = sink, false
    native.events.capture.relative = { available = true }
  end
  expect.equal(
    reports(function(): ()
      native.events.capture.relative = { available = false, reason = 'No relative pointer device.' }
    end, whole),
    'No relative pointer device.',
    'no relative injection'
  )
  expect.equal(state.notified[1].title, 'Relative mouse mode is unavailable', 'the title')
  expect.equal(reports(answer(nil), whole), 'The monitor mirror takes no input.', 'no sink')
  expect.equal(
    reports(answer(native.newWindow(999).sink), whole),
    "The monitor mirror's input does not reach the host desktop.",
    'a window sink'
  )
  expect.equal(
    reports(function(): ()
      native.events.capture.status.state = 'inactive'
    end, function(): ()
      native.events.capture.status.state = 'active'
    end),
    'Relative mouse mode sends captured input to the host desktop, so it needs host input capture.',
    'no capture'
  )
  expect.equal(
    reports(function(): ()
      mirror.kind = 'window'
    end, function(): ()
      mirror.kind = 'monitor'
    end),
    nil,
    'a window'
  )
  scene.close(state)
end)

return test
