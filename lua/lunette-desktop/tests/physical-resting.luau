-- The mouse beside controllers on the shipped desktop, over a monitor mirror, whose host desktop has one cursor.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

-- The seat that sent each position to the host since the last clear.
local senders: { string } = {}
function f.monitor.sink.pointer(_self: any, _x: number, _y: number, seat: any): boolean
  table.insert(senders, seat.name)
  return true
end

-- Points the right controller at the mirror from a height in metres, away from the middle where the mouse points.
local function aim(height: number): ()
  physical.aim(f, vector.create(0.5, height, -0.3), physical.position(f, 'mirror') + vector.create(0.2, 0.1, 0))
end

local function sent(run: () -> ()): string
  table.clear(senders)
  run()
  local seen: { [string]: boolean } = {}
  local names: { string } = {}
  for _, name in senders do
    if not seen[name] then
      seen[name] = true
      table.insert(names, name)
    end
  end
  table.sort(names)
  return table.concat(names, ' ')
end

test('a controller that rests on the table leaves the host cursor to the mouse', function()
  physical.point(f, 'mirror')
  aim(0.8)
  physical.run(f, 5)
  local function move(): ()
    physical.move(f, 3, 0)
    physical.move(f, 3, 0)
  end
  expect.equal(sent(move), 'laser.right lunette', 'both send positions while the controller is in use')
  for _ = 1, 40 do
    f.controls:step(0.1)
  end
  expect.equal(sent(move), 'lunette', 'only the mouse does once the controller rests')
  aim(0.9)
  expect.equal(
    sent(function(): ()
      physical.run(f, 2)
    end),
    'laser.right lunette',
    'and picking it up brings its ray back'
  )
end)

test('in relative mouse mode, a ray over the mirror moves the host cursor only to press', function()
  physical.point(f, 'mirror')
  physical.chord(f, 'lgui', 'space')
  physical.chord(f, 'p')
  physical.settle(f)
  local height = 0.8
  local function wave(): ()
    for _ = 1, 5 do
      height += 0.02
      aim(height)
      physical.move(f, 5, 0)
    end
  end
  expect.equal(sent(wave), '', 'a ray that sweeps over the mirror sends no position')
  expect.truthy(string.find(physical.received(f), 'mirror motion', 1, true), 'while the mouse sends its motion')
  physical.settle(f)
  local pressed = sent(function(): ()
    f.controls:button('right', 'trigger', true)
    physical.run(f, 1)
    f.controls:button('right', 'trigger', false)
    physical.run(f, 1)
  end)
  expect.equal(pressed, 'laser.right', 'a press goes where the ray points')
  expect.truthy(string.find(physical.received(f), 'mirror +left button', 1, true), 'and reaches the mirror')
  physical.chord(f, 'lgui', 'space')
  expect.equal(sent(wave), 'laser.right lunette', 'the ray moves the cursor again after the mode')
  physical.close(f)
end)

return test
