local testing = require '@testing'
local environment = require './support/environment'
local expect = testing.expect
local test = testing.suite()

local RELEASED = 'The mouse and keyboard control the host desktop again.'

-- Each reason capture can end with, and what its notification says.
local ENDINGS: { { reason: string, body: string, level: string } } = {
  { reason = 'chord', body = RELEASED, level = 'info' },
  { reason = 'request', body = RELEASED, level = 'info' },
  { reason = 'stall', body = `lunette stopped responding. {RELEASED}`, level = 'warning' },
  { reason = 'hidden', body = `The headset runtime stopped showing lunette. {RELEASED}`, level = 'warning' },
  { reason = 'locked', body = `The host locked its screen. {RELEASED}`, level = 'warning' },
  {
    reason = 'inactive',
    body = `The host switched to another virtual terminal or user session. {RELEASED}`,
    level = 'warning',
  },
  { reason = 'sleep', body = `The host went to sleep. {RELEASED}`, level = 'warning' },
  { reason = 'deactivated', body = `The host desktop deactivated portal capture. {RELEASED}`, level = 'warning' },
  { reason = 'hook-removed', body = `Windows removed lunette's input hook. {RELEASED}`, level = 'warning' },
  { reason = 'secure-desktop', body = `Windows switched to the secure desktop. {RELEASED}`, level = 'warning' },
}

local function start(env: environment.Environment): ()
  env.native.changeCapture { change = 'pending', state = 'pending', reason = 'held' }
  env.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
end

test('a start that takes effect at once notifies only the start, naming how to end it', function()
  local env = environment.boot()
  start(env)
  local started = environment.latest(env)
  expect.equal(started.title, 'Capture started')
  expect.equal(
    started.body,
    'The mouse and keyboard control lunette, and the host desktop receives none of their input. '
      .. 'Press Super+Shift+Escape, or use the wrist menu, to end it.',
    'the body names the capture chord as the bindings reference does'
  )
  expect.equal(started.level, 'info')
  env.running:step(2)
  expect.equal(#environment.history(env), 1, 'no waiting notice follows a start that took effect')
  env.running:close()
end)

test('each end notifies its reason, and only the latest capture toast shows', function()
  local env = environment.boot()
  for _, ending in ENDINGS do
    start(env)
    env.native.changeCapture {
      change = 'ended',
      state = 'inactive',
      reason = ending.reason :: any,
    }
    local notice = environment.latest(env)
    expect.equal(notice.title, 'Capture ended', ending.reason)
    expect.equal(notice.body, ending.body, ending.reason)
    expect.equal(notice.level, ending.level, ending.reason)
    expect.equal(environment.toasts(env), 'Capture ended', 'the end replaces the start toast')
  end
  start(env)
  env.native.changeCapture {
    change = 'ended',
    state = 'inactive',
    reason = 'failed',
    detail = 'the device vanished',
  }
  local failed = environment.latest(env)
  expect.equal(failed.body, `The capture source failed: the device vanished. {RELEASED}`, 'a failure names its detail')
  expect.equal(failed.level, 'error')
  expect.equal(#environment.history(env), 2 * (#ENDINGS + 1), 'the history keeps every notification')
  env.running:close()
end)

test('refused starts explain why', function()
  local env = environment.boot()
  local bodies: { [string]: string } = {
    hidden = 'The headset runtime is not showing lunette.',
    locked = 'The host screen is locked. Unlock it, and start capture again.',
    inactive = 'Another virtual terminal or user session is in front on the host.',
  }
  for reason, body in bodies do
    env.native.changeCapture { change = 'refused', state = 'inactive', reason = reason :: any }
    local refused = environment.latest(env)
    expect.equal(refused.title, 'Capture did not start', reason)
    expect.equal(refused.body, body, reason)
  end
  env.running:close()
end)

test('a start that no source could take names what to do for each source', function()
  local env = environment.boot()
  env.native.events.capture.status.unavailable = {
    {
      source = 'evdev',
      reason = 'lunette may not read the devices in /dev/input. To allow it, run `sudo usermod -aG input $USER`, '
        .. 'then log out and in',
    },
    { source = 'portal', reason = 'the desktop portal backend has no InputCapture interface.' },
  }
  env.native.changeCapture { change = 'refused', state = 'inactive', reason = 'unavailable' }
  local refused = environment.latest(env)
  expect.equal(refused.title, 'Capture is unavailable')
  expect.equal(
    refused.body,
    'Input devices: lunette may not read the devices in /dev/input. To allow it, run '
      .. '`sudo usermod -aG input $USER`, then log out and in. '
      .. 'Desktop portal: the desktop portal backend has no InputCapture interface.',
    'each source as one sentence'
  )
  env.running:close()
end)

test('a portal start says at once that the screen edge starts capture', function()
  local env = environment.boot()
  env.native.changeCapture { change = 'pending', state = 'pending', reason = 'opening' }
  env.running:step(1.1)
  expect.equal(environment.latest(env).title, 'Capture is opening its input source', 'a dialog can take a while')
  env.native.changeCapture { change = 'pending', state = 'pending', reason = 'barrier' }
  local armed = environment.latest(env)
  expect.equal(armed.title, 'Capture starts at the screen edge')
  expect.equal(armed.body, 'Move the host pointer past the right edge of the rightmost screen to start capture.')
  env.native.changeCapture { change = 'started', state = 'active', source = 'portal' }
  expect.equal(environment.toasts(env), 'Capture started', 'the crossing replaces it')
  env.running:close()
end)

test('a start that waits for held keys says so after a moment, until it takes effect', function()
  local env = environment.boot()
  env.native.changeCapture { change = 'pending', state = 'pending', reason = 'held' }
  env.running:step(0.5)
  expect.equal(#environment.history(env), 0, 'a brief wait posts nothing')
  env.running:step(0.6)
  local waiting = environment.latest(env)
  expect.equal(waiting.title, 'Capture is waiting')
  expect.equal(waiting.body, 'Capture starts once no key or button is held.')
  env.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  expect.equal(environment.toasts(env), 'Capture started', 'the start replaces the waiting toast')
  env.running:close()
end)

test('a request that changes nothing keeps the wait and posts nothing', function()
  local env = environment.boot()
  env.native.changeCapture { change = 'pending', state = 'pending', reason = 'held' }
  env.running:step(0.5)
  env.native.changeCapture { change = 'unchanged', state = 'pending', source = 'evdev' }
  expect.equal(#environment.history(env), 0, 'the answer posts nothing')
  env.running:step(0.6)
  expect.equal(environment.latest(env).title, 'Capture is waiting', 'the wait still notifies')
  env.native.changeCapture { change = 'unchanged', state = 'inactive' }
  expect.equal(#environment.history(env), 1, 'an unchanged stop posts nothing either')
  env.running:close()
end)

test('a start that gives up names what stayed held and does not claim a release', function()
  local env = environment.boot()
  env.native.changeCapture { change = 'pending', state = 'pending', reason = 'held' }
  env.native.changeCapture {
    change = 'ended',
    state = 'inactive',
    reason = 'held',
    detail = 'A (evdev 30) stayed held for 10 s',
  }
  local gaveUp = environment.latest(env)
  expect.equal(gaveUp.title, 'Capture did not start')
  expect.equal(gaveUp.body, 'A (evdev 30) stayed held for 10 s. Release it and start capture again.')
  expect.equal(gaveUp.level, 'warning')
  env.running:close()
end)

test('a start that ends before it takes the devices claims no release', function()
  local env = environment.boot()
  local endings: { { reason: string, title: string, body: string } } = {
    {
      reason = 'request',
      title = 'Capture start cancelled',
      body = 'The mouse and keyboard still control the host desktop.',
    },
    {
      reason = 'locked',
      title = 'Capture did not start',
      body = 'The host locked its screen. The mouse and keyboard still control the host desktop.',
    },
  }
  for _, ending in endings do
    env.native.changeCapture { change = 'pending', state = 'pending', reason = 'barrier' }
    env.native.changeCapture { change = 'ended', state = 'inactive', reason = ending.reason :: any }
    local notice = environment.latest(env)
    expect.equal(notice.title, ending.title, ending.reason)
    expect.equal(notice.body, ending.body, ending.reason)
  end
  env.running:close()
end)

test('while nothing names the chord, the start names only the wrist menu', function()
  local env = environment.boot {
    setup = function(native: testing.Native)
      native.events.capture.bindings = {}
    end,
  }
  start(env)
  expect.equal(
    environment.latest(env).body,
    'The mouse and keyboard control lunette, and the host desktop receives none of their input. '
      .. 'Use the wrist menu to end it.'
  )
  env.running:close()
end)

return test
