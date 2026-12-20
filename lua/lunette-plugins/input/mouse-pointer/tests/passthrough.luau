-- Covers mirror passthrough: its binding over a monitor mirror starts it, raw relative motion, the buttons, the wheel,
-- and every key reach the mirror's host sink, it shadows every other mouse and keyboard binding, the chord that ends it
-- reaches the host in no part, the cursor reappears where it started, capture's end ends it, as do a locked, hidden,
-- or dead mirror, a dead sink, and failed relative motion, stopping the plugin releases what it holds on the host, a
-- held button and a held modifier stay right around it, and it reports when it is unavailable.
local testing = require '@testing'
local keys = require '@lunette-contracts/keys'
local scene = require './support/scene'
local expect = testing.expect
local test = testing.suite()

local CODES = keys.CODES

type Setup = {
  state: scene.Scene,
  probe: any,
  runs: { count: number },
}

-- A mirror ahead of the head, captured input on it, and a probe binding of F1 that counts its runs.
local function boot(options: { read capture: boolean? }?): Setup
  local state = scene.boot { config = { headset = true, mirrorCursor = 'lunette' } }
  scene.panel(state, 'mirror', { kind = 'monitor', at = vector.pack(0, 0, -2) })
  local setup: Setup = { state = state, probe = nil, runs = { count = 0 } }
  setup.probe = state.bindings:register(state.owner, {
    name = 'probe',
    description = 'Counts its runs.',
    context = 'always',
    keyboardMouse = { inputs = { { kind = 'key', controls = { 'f1' } } } },
    controllers = { inputs = { { kind = 'controller', controls = { 'thumbrest' } } } },
    run = function()
      setup.runs.count += 1
    end,
  })
  if not options or options.capture ~= false then
    scene.capture(state)
    scene.move(state, 0, 0, 'capture')
  else
    scene.move(state, 0, 0, 'window')
  end
  scene.frame(state)
  return setup
end

-- Presses Super+Shift+Escape and releases it, through capture or the desktop window.
local function chord(state: scene.Scene, window: boolean?): ()
  if window then
    state.native.events.held.lgui = true
    state.native.events.held.lshift = true
    lovr.keypressed('escape', 0, false)
    state.native.events.held.lgui = nil
    state.native.events.held.lshift = nil
    return
  end
  state.native.captureKey('lgui', 'press', { super = true })
  state.native.captureKey('lshift', 'press', { super = true, shift = true })
  state.native.captureKey('escape', 'press', { super = true, shift = true })
  state.native.captureKey('escape', 'release', { super = true, shift = true })
  state.native.captureKey('lshift', 'release', { super = true })
  state.native.captureKey('lgui', 'release')
end

local function tap(state: scene.Scene, key: KeyCode): ()
  state.native.captureKey(key, 'press')
  state.native.captureKey(key, 'release')
end

-- The host key calls since the last call, as code and pressed pairs: the presses in order, then the releases, which
-- leave in no particular order, sorted.
local function hostKeys(state: scene.Scene): { string }
  local presses: { string } = {}
  local releases: { string } = {}
  for _, call in scene.calls(state, 'key') do
    if call[3] then
      table.insert(presses, `{call[2]}:down`)
    else
      table.insert(releases, `{call[2]}:up`)
    end
  end
  table.sort(releases)
  table.clear(state.native.events.input)
  table.move(releases, 1, #releases, #presses + 1, presses)
  return presses
end

local function sorted(values: { string }): string
  table.sort(values)
  return table.concat(values, ' ')
end

test('the binding over a mirror starts passthrough, and motion, buttons, and the wheel reach the host', function()
  local setup = boot()
  local state = setup.state
  local before = assert(scene.cursor(state), 'the lunette cursor shows over the mirror')
  chord(state)
  scene.frame(state)
  expect.equal(scene.cursor(state), nil, 'passthrough hides the cursor')
  table.clear(state.native.events.input)

  scene.move(state, 5, -3, 'capture')
  state.native.captureMouse { kind = 'press', x = 0, y = 0, button = 1 }
  state.native.captureMouse { kind = 'release', x = 0, y = 0, button = 1 }
  state.native.captureMouse { kind = 'press', x = 0, y = 0, button = 4 }
  state.native.captureMouse { kind = 'wheel', dx = 0, dy = 2 }
  scene.frame(state)
  local moved = scene.calls(state, 'moveRelative')
  expect.equal(#moved, 1, 'one relative motion')
  expect.equal(moved[1][2], 5, 'rightward')
  expect.equal(moved[1][3], -3, 'and up')
  expect.equal(#scene.calls(state, 'pointer'), 0, 'no absolute position')
  local pressed = scene.calls(state, 'button')
  expect.equal(#pressed, 3, 'the press, its release, and a side button')
  expect.equal(`{pressed[1][2]} {pressed[1][3]} {pressed[2][3]} {pressed[3][2]}`, 'left true false back', 'the buttons')
  local scrolled = scene.calls(state, 'scroll')
  expect.equal(scrolled[1][3], -20, 'two detents up')

  chord(state)
  scene.frame(state)
  -- The side button pressed during passthrough is released on the host even after it ends.
  state.native.captureMouse { kind = 'release', x = 0, y = 0, button = 4 }
  local released = scene.calls(state, 'button')
  expect.equal(`{released[#released][2]} {released[#released][3]}`, 'back false', 'the side button is released there')
  local after = assert(scene.cursor(state), 'the cursor shows again')
  expect.near(vector.magnitude(after - before), 0, 1e-6, 'where passthrough started')
  scene.close(state)
end)

test('every key reaches the host, the ending chord in no part, and a held key is released there later', function()
  local setup = boot()
  local state = setup.state
  chord(state)
  scene.frame(state)
  table.clear(state.native.events.input)

  tap(state, 'a')
  scene.frame(state)
  expect.equal(table.concat(hostKeys(state), ' '), `{CODES.a}:down {CODES.a}:up`, 'a key and its release')

  -- A bound chord of another plugin is shadowed and goes to the host as it is.
  tap(state, 'f1')
  state.native.captureKey('lgui', 'press', { super = true })
  tap(state, 'home')
  state.native.captureKey('lgui', 'release')
  scene.frame(state)
  expect.equal(setup.runs.count, 0, 'the probe binding does not run')
  expect.falsy(setup.probe:applies 'keyboardMouse', 'mouse and keyboard bindings do not apply')
  expect.truthy(setup.probe:applies 'controllers', 'controller bindings still apply')
  local sent = hostKeys(state)
  expect.equal(
    table.concat(sent, ' ', 1, 3),
    `{CODES.f1}:down {CODES.leftMeta}:down {CODES.home}:down`,
    'the modifier goes once the next key shows it begins no ending chord'
  )
  expect.equal(
    sorted { sent[4], sent[5], sent[6] },
    sorted { `{CODES.f1}:up`, `{CODES.leftMeta}:up`, `{CODES.home}:up` },
    'and each is released'
  )

  -- A modifier tapped alone still reaches the host.
  tap(state, 'lshift')
  scene.frame(state)
  expect.equal(table.concat(hostKeys(state), ' '), `{CODES.leftShift}:down {CODES.leftShift}:up`, 'a lone Shift')

  state.native.captureKey('a', 'press')
  chord(state)
  scene.frame(state)
  expect.equal(table.concat(hostKeys(state), ' '), `{CODES.a}:down`, 'the ending chord reaches the host in no part')
  expect.truthy(setup.probe:applies 'keyboardMouse', 'bindings apply again')
  state.native.captureKey('a', 'release')
  scene.frame(state)
  expect.equal(table.concat(hostKeys(state), ' '), `{CODES.a}:up`, 'the key held through the end is released')
  tap(state, 'f1')
  expect.equal(setup.runs.count, 1, 'and the probe binding runs again')
  scene.close(state)
end)

test('a button held when passthrough starts is not pressed again when it ends', function()
  local setup = boot()
  local state = setup.state
  state.native.captureMouse { kind = 'press', x = 0, y = 0, button = 1 }
  scene.frame(state)
  chord(state)
  scene.frame(state)
  state.native.captureMouse { kind = 'release', x = 0, y = 0, button = 1 }
  scene.frame(state)
  chord(state)
  scene.frame(state)
  expect.truthy(setup.probe:applies 'keyboardMouse', 'passthrough ended')
  table.clear(state.native.events.input)
  scene.frame(state)
  scene.frame(state)
  for _, call in scene.calls(state, 'button') do
    expect.falsy(call[3], `the pointer presses no {call[2]} button after passthrough`)
  end
  state.native.captureMouse { kind = 'press', x = 0, y = 0, button = 1 }
  scene.frame(state)
  local pressed = scene.calls(state, 'button')
  local last = pressed[#pressed]
  expect.equal(if last then `{last[2]} {last[3]}` else 'nothing', 'left true', 'and a new press reaches the mirror')
  scene.close(state)
end)

test('a withheld chord modifier reaches the host before a mouse press or the wheel', function()
  local setup = boot()
  local state = setup.state
  chord(state)
  scene.frame(state)
  table.clear(state.native.events.input)

  state.native.captureKey('lgui', 'press', { super = true })
  state.native.captureMouse { kind = 'press', x = 0, y = 0, button = 1 }
  local order: { string } = {}
  for _, call in state.native.events.input do
    table.insert(order, `{call[1]}:{call[2]}:{call[3]}`)
  end
  expect.equal(
    table.concat(order, ' '),
    `key:{CODES.leftMeta}:true button:left:true`,
    'Super goes to the host before the press it modifies'
  )
  state.native.captureMouse { kind = 'release', x = 0, y = 0, button = 1 }
  state.native.captureKey('lgui', 'release')
  scene.frame(state)
  table.clear(state.native.events.input)

  state.native.captureKey('lshift', 'press', { shift = true })
  state.native.captureMouse { kind = 'wheel', dx = 0, dy = 1 }
  table.clear(order)
  for _, call in state.native.events.input do
    table.insert(order, `{call[1]}:{call[2]}`)
  end
  expect.equal(table.concat(order, ' '), `key:{CODES.leftShift} scroll:0`, 'Shift goes before the wheel')
  state.native.captureKey('lshift', 'release')
  scene.frame(state)
  scene.close(state)
end)

test('a mirror that is locked or hidden during passthrough ends it', function()
  for _, field in { 'locked', 'hidden' } do
    local setup = boot()
    local state = setup.state
    chord(state)
    scene.frame(state)
    expect.falsy(setup.probe:applies 'keyboardMouse', 'passthrough runs')
    local mirror = state.panels[1] :: any
    mirror[field] = true
    scene.frame(state)
    expect.truthy(setup.probe:applies 'keyboardMouse', `a {field} mirror ends passthrough`)
    table.clear(state.native.events.input)
    scene.move(state, 5, 0, 'capture')
    scene.frame(state)
    expect.equal(#scene.calls(state, 'moveRelative'), 0, `no motion reaches the {field} mirror's host`)
    scene.close(state)
  end
end)

test('stopping the plugin mid-passthrough releases the keys and buttons it holds on the host', function()
  local setup = boot()
  local state = setup.state
  chord(state)
  scene.frame(state)
  state.native.captureKey('a', 'press')
  state.native.captureMouse { kind = 'press', x = 0, y = 0, button = 4 }
  scene.frame(state)
  table.clear(state.native.events.input)
  local instance = state.running.session.instances['desktop/mouse-pointer']
  instance:disable()
  state.running.session.runtime:drain()
  local released: { string } = {}
  for _, call in state.native.events.input do
    table.insert(released, `{call[1]}:{call[2]}:{call[3]}`)
  end
  table.sort(released)
  expect.equal(table.concat(released, ' '), `button:back:false key:{CODES.a}:false`, 'both are released')
  state.native.captureKey('a', 'release')
  scene.close(state)
end)

test('passthrough ends when its sink or its mirror dies, and when relative motion fails', function()
  for _, case in { 'sink', 'mirror', 'relative' } do
    local setup = boot()
    local state = setup.state
    chord(state)
    scene.frame(state)
    expect.falsy(setup.probe:applies 'keyboardMouse', 'passthrough runs')
    local mirror = state.panels[1] :: any
    if case == 'sink' then
      mirror.source.sink.dead = true
    elseif case == 'mirror' then
      mirror.dead = true
    else
      state.native.events.capture.relative = { available = false, reason = 'The relative device went away.' }
      scene.move(state, 5, 0, 'capture')
    end
    scene.frame(state)
    expect.truthy(setup.probe:applies 'keyboardMouse', `passthrough ends when the {case} fails`)
    if case == 'relative' then
      expect.equal(state.notified[1].body, 'The relative device went away.', 'and reports why')
    end
    scene.close(state)
  end
end)

test('a chord modifier withheld when passthrough ends reaches the host in no part', function()
  for _, case in { 'locked', 'hidden', 'sink', 'mirror', 'relative' } do
    local setup = boot()
    local state = setup.state
    chord(state)
    scene.frame(state)
    expect.falsy(setup.probe:applies 'keyboardMouse', 'passthrough runs')
    -- A lone Super press that could still start the ending chord is withheld.
    state.native.captureKey('lgui', 'press', { super = true })
    scene.frame(state)
    table.clear(state.native.events.input)
    local mirror = state.panels[1] :: any
    if case == 'sink' then
      mirror.source.sink.dead = true
    elseif case == 'mirror' then
      mirror.dead = true
    elseif case == 'relative' then
      state.native.events.capture.relative = { available = false, reason = 'The relative device went away.' }
      scene.move(state, 5, 0, 'capture')
    else
      mirror[case] = true
    end
    scene.frame(state)
    expect.truthy(setup.probe:applies 'keyboardMouse', `passthrough ends when the {case} fails`)
    state.native.captureKey('lgui', 'release')
    scene.frame(state)
    scene.frame(state)
    expect.equal(#scene.calls(state, 'key'), 0, `the withheld Super never reaches the host after the {case} ends it`)
    scene.close(state)
  end
end)

test('ending capture ends passthrough, and the cursor shows where it started', function()
  local setup = boot()
  local state = setup.state
  local before = assert(scene.cursor(state))
  chord(state)
  scene.move(state, 400, 0, 'capture')
  scene.frame(state)
  state.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'toggle' }
  scene.frame(state)
  expect.truthy(setup.probe:applies 'keyboardMouse', 'passthrough ended')
  local after = assert(scene.cursor(state), 'the cursor shows again')
  expect.near(vector.magnitude(after - before), 0, 1e-6, 'where passthrough started')
  scene.close(state)
end)

test('without relative injection or capture, passthrough reports that it is unavailable and does not start', function()
  local setup = boot()
  local state = setup.state
  state.native.events.capture.relative = { available = false, reason = 'No relative pointer device.' }
  chord(state)
  scene.frame(state)
  expect.equal(#state.notified, 1, 'one report')
  expect.equal(state.notified[1].title, 'Mirror passthrough is unavailable', 'the title')
  expect.equal(state.notified[1].body, 'No relative pointer device.', 'the reason')
  expect.truthy(scene.cursor(state), 'the cursor still shows')
  expect.truthy(setup.probe:applies 'keyboardMouse', 'and the bindings apply')
  scene.close(state)

  local windowed = boot { capture = false }
  chord(windowed.state, true)
  scene.frame(windowed.state)
  expect.equal(#windowed.state.notified, 1, 'one report without capture')
  expect.truthy(string.find(windowed.state.notified[1].body or '', 'capture', 1, true), 'naming capture')
  scene.close(windowed.state)
end)

test('a mirror whose input does not reach the host reports why passthrough cannot start', function()
  local setup = boot()
  local state = setup.state
  local mirror = state.panels[1] :: any
  mirror.sink = function(): any
    return nil
  end
  chord(state)
  scene.frame(state)
  local windowSink = state.native.newWindow(999).sink
  mirror.sink = function(): any
    return windowSink
  end
  chord(state)
  scene.frame(state)
  expect.equal(#state.notified, 2, 'one report for each refusal')
  expect.equal(state.notified[1].body, 'The monitor mirror takes no input.', 'a mirror without a sink')
  expect.equal(state.notified[2].body, "The monitor mirror's input does not reach the host desktop.", 'a window sink')
  expect.truthy(setup.probe:applies 'keyboardMouse', 'passthrough never started')
  scene.close(state)
end)

test('the binding starts passthrough over the mirror where a withdrawn cursor rests', function()
  local setup = boot()
  local state = setup.state
  scene.frame(state, 4)
  expect.equal(scene.cursor(state), nil, 'the cursor withdraws after a pause')
  chord(state)
  scene.frame(state)
  expect.falsy(setup.probe:applies 'keyboardMouse', 'passthrough starts')
  table.clear(state.native.events.input)
  scene.move(state, 3, 0, 'capture')
  scene.frame(state)
  expect.equal(#scene.calls(state, 'moveRelative'), 1, 'and motion reaches the host')
  scene.close(state)
end)

test('the binding does nothing over anything but a monitor mirror', function()
  local state = scene.boot()
  scene.panel(state, 'window', { kind = 'window', at = vector.pack(0, 0, -2) })
  scene.capture(state)
  scene.move(state, 0, 0, 'capture')
  scene.frame(state)
  chord(state)
  scene.frame(state)
  expect.truthy(scene.cursor(state), 'the cursor still shows')
  expect.equal(#state.notified, 0, 'nothing is reported')
  scene.close(state)
end)

return test
