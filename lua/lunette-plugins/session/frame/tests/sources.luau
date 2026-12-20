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
  env.native.captureKey('ralt', 'release')
  env.native.captureKey('lalt', 'press', { alt = true })
  env.native.captureKey('e', 'press', { alt = true })

  expect.equal(table.concat(keys[2].modifiers, ','), 'mod5', 'held Right Alt is the level-three modifier')
  expect.equal(table.concat(texts[1].modifiers, ','), 'mod5', 'captured text reads the same keys')
  expect.equal(table.concat(keys[4].modifiers, ','), 'alt', 'after its release, Left Alt is Alt')
  env.session:close()
end)

return test
