-- The actions that the keyboard starts on the shipped desktop: the menu, which takes keyboard focus, and relative mouse
-- mode over a mirror.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

local function leader(): ()
  physical.chord(f, 'lgui', 'space')
end

test('Super+M opens the menu with focus on its first action, and the arrows and Return use it', function()
  local ran: { string } = {}
  for _, label in { 'First', 'Second' } do
    f.menu:register(f.owner :: any, {
      id = 'testing/' .. string.lower(label),
      label = label,
      group = 'Main',
      -- Before the shipped actions.
      order = if label == 'First' then -2 else -1,
      run = function(): ()
        table.insert(ran, label)
      end,
    })
  end
  physical.focus(f, 'window')
  physical.chord(f, 'lgui', 'm')
  physical.run(f, 6)
  physical.chord(f, 'return')
  physical.chord(f, 'down')
  physical.chord(f, 'return')
  expect.equal(table.concat(ran, ' '), 'First Second', 'Return runs the action with focus, and the arrow moves it')
  expect.equal(physical.received(f), '', 'the window receives none of it')
end)

test('the leader then P sends relative motion, buttons, and keys to the host until the leader ends it', function()
  physical.point(f, 'mirror')
  physical.settle(f)
  leader()
  physical.chord(f, 'p')
  physical.move(f, 12, 3)
  physical.press(f, 'lgui')
  physical.button(f, 1, true)
  physical.button(f, 1, false)
  physical.release(f, 'lgui')
  physical.chord(f, 'lgui', 'g')
  physical.chord(f, 'lgui', 'lshift', 'escape')
  physical.wheel(f, 1)
  expect.equal(
    physical.received(f),
    'mirror motion, mirror +super, mirror +left button, mirror -left button, mirror -super, mirror +super, mirror +g, '
      .. 'mirror -g, mirror -super, mirror +super, mirror +shift, mirror +escape, mirror -escape, mirror -shift, '
      .. 'mirror -super, mirror wheel',
    'everything reaches the host'
  )
  physical.settle(f)
  leader()
  expect.falsy(physical.shows(f, 'Super+...'), 'the leader only ends the mode')
  physical.move(f, 1, 0)
  expect.equal(physical.received(f), '', 'and the motion is lunette again')
  physical.click(f)
  physical.chord(f, 'q')
  expect.equal(
    physical.received(f),
    'mirror +left button, mirror -left button, mirror +q, mirror -q',
    'the next click and key go to the mirror'
  )
  leader()
  expect.truthy(physical.shows(f, 'Super+...'), 'outside the mode the leader arms again')
  physical.chord(f, 'escape')
end)

test('relative mouse mode ends when a controller gives focus away and when capture ends', function()
  physical.point(f, 'mirror')
  leader()
  physical.chord(f, 'p')
  physical.settle(f)
  local other = f.focus:register(f.owner :: any, {
    kind = 'local',
    keymapSeat = nil,
    wantsKeyboard = false,
    receiver = {
      key = function(): boolean
        return false
      end,
      text = function(): boolean
        return false
      end,
    },
  })
  expect.truthy(other:focus(), 'another target takes focus')
  physical.step()
  physical.move(f, 5, 0)
  expect.equal(physical.received(f), '', 'the motion is lunette again')
  other:destroy()
  leader()
  physical.chord(f, 'p')
  physical.press(f, 'w')
  f.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'request' }
  expect.equal(physical.received(f), 'mirror +w, mirror -w', 'the end of capture releases the key on the host')
  physical.close(f)
end)

return test
