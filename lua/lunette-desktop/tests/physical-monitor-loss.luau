-- A monitor that goes while a mouse button is down on the host, which has one mouse and keeps the button down until some
-- sink releases it.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local PRESSED = 'mirror +left button'
local RELEASED = 'mirror +left button, mirror -left button'

local function lose(f: physical.Fixture): ()
  f.monitor.dead, f.monitor.sink.dead = true, true
  f.native.events.monitors = {}
end

test('a button that the cursor holds on the host is released there when the monitor goes', function()
  local f = physical.boot()
  physical.focus(f, 'mirror')
  physical.button(f, 1, true)
  physical.step()
  expect.equal(physical.received(f), PRESSED, 'the press')
  lose(f)
  physical.step()
  physical.step()
  physical.button(f, 1, false)
  physical.step()
  expect.equal(physical.received(f), RELEASED, 'the host button comes up, once')
  physical.close(f)
end)

test('a button held in relative mouse mode is released on the host after the monitor has gone', function()
  local f = physical.boot()
  physical.focus(f, 'mirror')
  physical.chord(f, 'lgui', 'space')
  physical.chord(f, 'p')
  physical.settle(f)
  physical.button(f, 1, true)
  lose(f)
  physical.step()
  physical.button(f, 1, false)
  physical.step()
  expect.equal(physical.received(f), RELEASED, 'the host button comes up, once')
  physical.close(f)
end)

return test
