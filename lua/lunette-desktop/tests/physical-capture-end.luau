-- What host input capture leaves behind when it ends on the shipped desktop: nothing that the leader armed or swallowed.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

local function leader(): ()
  physical.chord(f, 'lgui', 'space')
end

local function recapture(): ()
  table.clear(f.held)
  f.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'chord' }
  f.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  physical.step()
end

test('the end of capture disarms the leader, whether or not key releases come before it', function()
  physical.focus(f, 'mirror')
  for _, released in { true, false } do
    if released then
      leader()
    else
      physical.press(f, 'lgui', 'space')
    end
    expect.truthy(physical.shows(f, 'Super+...'), 'the leader arms')
    recapture()
    expect.falsy(physical.shows(f, 'Super+...'), 'the end of capture disarms')
    physical.settle(f)
    physical.type(f, 'q')
    expect.equal(physical.received(f), 'mirror +q, mirror -q', "the next capture's first key reaches the mirror")
  end
end)

test('a button that the leader swallowed as capture ended is an ordinary button in the next capture', function()
  physical.focus(f, 'mirror')
  leader()
  physical.button(f, 3, true)
  physical.step()
  recapture()
  physical.settle(f)
  physical.click(f, 3)
  expect.equal(
    physical.received(f),
    'mirror +middle button, mirror -middle button',
    'the host gets the press and release'
  )
  physical.close(f)
end)

return test
