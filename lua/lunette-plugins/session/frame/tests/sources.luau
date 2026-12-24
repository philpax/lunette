local testing = require '@testing'
local expect = testing.expect
local plugin = require '@lunette-plugin'
local frameContract = require '@lunette-contracts/frame'
local environment = require './support/environment'

local test = testing.suite()

test('window and captured input pass through the same handlers, each tagged with its source', function()
  local env = environment.start()
  local trace: { string } = {}
  environment.consumer(env, 'frame-sources', function(context: plugin.Context, service: frameContract.Service)
    service:onKey(context, {
      phase = 'delivery',
      run = function(event: frameContract.HostKeyEvent)
        trace[#trace + 1] = `key:{event.key}:{event.source}`
      end,
    })
    service:onText(context, {
      phase = 'delivery',
      run = function(event: frameContract.HostTextEvent)
        trace[#trace + 1] = `text:{event.text}:{event.source}`
      end,
    })
    service:onMouse(context, {
      run = function(event: frameContract.HostMouseEvent)
        trace[#trace + 1] = `{event.kind}:{event.source}`
      end,
    })
  end)

  lovr.keypressed('a', 4, false)
  lovr.textinput('a', 97)
  lovr.mousemoved(1, 2, 1, 2)
  env.native.captureKey('b', 'press')
  env.native.captureText 'b'
  env.native.captureMouse { kind = 'move', x = 3, y = 4, dx = 3, dy = 4 }
  env.native.captureMouse { kind = 'press', x = 3, y = 4, button = 1 }
  env.native.captureMouse { kind = 'wheel', dx = 0, dy = 1 }

  expect.equal(
    table.concat(trace, ' '),
    'key:a:window text:a:window move:window key:b:capture text:b:capture move:capture press:capture wheel:capture',
    'every event names its source'
  )
  env.session:close()
end)

test('captured modifiers come from the keys capture holds, not from the desktop window', function()
  local env = environment.start()
  local keys: { frameContract.HostKeyEvent } = {}
  local texts: { frameContract.HostTextEvent } = {}
  environment.consumer(
    env,
    'frame-captured-modifiers',
    function(context: plugin.Context, service: frameContract.Service)
      service:onKey(context, {
        run = function(event: frameContract.HostKeyEvent)
          keys[#keys + 1] = event
        end,
      })
      service:onText(context, {
        run = function(event: frameContract.HostTextEvent)
          texts[#texts + 1] = event
        end,
      })
    end
  )
  -- The desktop window holds Left Ctrl, which captured events must not see.
  env.native.events.held.lctrl = true

  env.native.captureKey('ralt', 'press', { alt = true })
  env.native.captureKey('e', 'press', { alt = true })
  env.native.captureText('€', { alt = true })
  env.native.captureKey('e', 'release', { alt = true })
  env.native.captureKey('ralt', 'release')
  env.native.captureKey('lalt', 'press', { alt = true })
  env.native.captureKey('e', 'press', { alt = true })

  expect.equal(table.concat(keys[2].modifiers, ','), 'mod5', 'held Right Alt is the level-three modifier')
  expect.equal(table.concat(texts[1].modifiers, ','), 'mod5', 'captured text reads the same keys')
  expect.equal(table.concat(keys[4].modifiers, ','), 'alt', 'after its release, Left Alt is Alt')
  env.session:close()
end)

test('the key state answers a key held in the desktop window or through capture, until its release', function()
  local env = environment.start()
  local service: frameContract.Service? = nil
  environment.consumer(env, 'frame-key-state', function(_context: plugin.Context, given: frameContract.Service)
    service = given
  end)
  local frame = assert(service)
  env.native.events.held.lctrl = true
  env.native.captureKey('lgui', 'press')
  expect.truthy(frame:isKeyDown 'lctrl', 'a key the desktop window holds')
  expect.truthy(frame:isKeyDown 'lgui', 'a key capture holds')
  expect.falsy(frame:isKeyDown 'a', 'a key nothing holds')
  env.native.captureKey('lgui', 'release')
  env.native.events.held.lctrl = nil
  expect.falsy(frame:isKeyDown 'lgui', 'a captured release ends the hold')
  expect.falsy(frame:isKeyDown 'lctrl', 'the window reports its own release')
  env.session:close()
end)

test("the end of capture releases the keys capture held, and leaves the desktop window's", function()
  local env = environment.start()
  local service: frameContract.Service? = nil
  local keys: { frameContract.HostKeyEvent } = {}
  environment.consumer(env, 'frame-capture-end', function(context: plugin.Context, given: frameContract.Service)
    service = given
    given:onKey(context, {
      run = function(event: frameContract.HostKeyEvent)
        keys[#keys + 1] = event
      end,
    })
  end)
  local frame = assert(service)
  env.native.events.held.lctrl = true
  env.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  env.native.captureKey('lgui', 'press', { super = true })
  env.native.captureKey('ralt', 'press', { super = true, alt = true })
  env.native.changeCapture { change = 'refused', state = 'active', reason = 'unavailable' }
  expect.truthy(frame:isKeyDown 'lgui', 'a change that ends nothing keeps the keys capture holds')
  env.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'secure-desktop' }
  expect.falsy(frame:isKeyDown 'lgui', 'a key capture held is released when capture ends')
  expect.falsy(frame:isKeyDown 'ralt', 'every key capture held is released')
  expect.truthy(frame:isKeyDown 'lctrl', 'the desktop window keeps its own keys')

  env.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  env.native.captureKey('lalt', 'press', { alt = true })
  env.native.captureKey('e', 'press', { alt = true })
  expect.equal(table.concat(keys[#keys].modifiers, ','), 'alt', 'a later captured event sees no stale Right Alt')
  env.session:close()
end)

test('a forwarded key keeps the source of the event that a binding handler consumed', function()
  local env = environment.start()
  local delivered: { string } = {}
  local withheld: { frameContract.HostKeyEvent } = {}
  local service: frameContract.Service? = nil
  environment.consumer(env, 'frame-forward-source', function(context: plugin.Context, given: frameContract.Service)
    service = given
    given:onKey(context, {
      phase = 'binding',
      run = function(event: frameContract.HostKeyEvent): boolean?
        withheld[#withheld + 1] = event
        return true
      end,
    })
    given:onKey(context, {
      phase = 'delivery',
      run = function(event: frameContract.HostKeyEvent)
        delivered[#delivered + 1] = `{event.key}:{event.source}`
      end,
    })
  end)
  env.native.captureKey('lshift', 'press')
  lovr.keypressed('rshift', 0, false)
  local frame = assert(service)
  frame:forwardKey(withheld[1])
  frame:forwardKey(withheld[2])
  expect.equal(table.concat(delivered, ' '), 'lshift:capture rshift:window', 'each keeps its source')
  env.session:close()
end)

return test
