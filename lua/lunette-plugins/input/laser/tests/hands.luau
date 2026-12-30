-- Covers tracked bare hands through fake XR: a hand with a skeleton and no controller points with its pinch ray through
-- a hand pointer, its pinch presses, a hand that becomes a controller again moves to the controller pointer, and the
-- laser registers the hand's press and scroll at activation.
local testing = require '@testing'
local expect = testing.expect
local laserContract = require '@lunette-contracts/laser'
local bindings = require '@lunette-contracts/bindings'
local vrUi = require '@testing/vr-ui'

local test = testing.suite()

type Seen = { kinds: { string }, buttons: { string } }

local function surface(seen: Seen): laserContract.Surface
  return {
    dead = false,
    raycast = function(): (number, number, number)
      return 1, 2, 3
    end,
    onPointer = function(_: laserContract.Surface, event: laserContract.PointerEvent)
      seen.kinds[#seen.kinds + 1] = event.kind
      if event.kind == 'press' then
        seen.buttons[#seen.buttons + 1] = event.button
      end
    end,
  } :: any
end

local function count(seen: Seen, kind: string): number
  local total = 0
  for _, each in seen.kinds do
    if each == kind then
      total += 1
    end
  end
  return total
end

test('a tracked bare hand points and presses through a hand pointer of its pinch ray', function()
  local native = testing.native()
  local controls = vrUi.hands(native)
  local session = testing.start { 'theme', 'drops', 'focus', 'interaction', 'laser' }
  local observed = session:observe(laserContract.capability)
  local service, owner = assert(observed.service), assert(observed.context)
  local attached = service:attach(owner)
  local left = native.events.controllers.left
  controls:tracked('right', false)
  controls:pose('left', lovr.math.newMat4())
  left.skeleton = {}
  local seen: Seen = { kinds = {}, buttons = {} }
  local target = surface(seen)
  service:update { target }
  local pointer = assert(service:pointer 'left')
  expect.equal(pointer.kind, 'hand', 'a hand with a skeleton and no controller points as a hand')
  expect.equal(attached[1].pointer, pointer, "the laser's pointer is the hand pointer")
  expect.equal(count(seen, 'enter'), 1, 'the pinch ray hovers the surface')
  controls:button('left', 'trigger', true)
  service:update { target }
  expect.equal(table.concat(seen.buttons, ','), 'left', 'the pinch presses the primary button')
  controls:button('left', 'trigger', false)
  service:update { target }
  left.skeleton = nil
  service:update { target }
  local controller = assert(service:pointer 'left')
  expect.equal(controller.kind, 'controller', 'a hand that holds a controller again points as a controller')
  expect.truthy(count(seen, 'leave') >= 1, 'the hand pointer withdraws from what it hovered')
  expect.equal(pointer.hovered, nil, 'and hovers nothing')
  expect.equal(controller.hovered, target, 'while the controller pointer takes over')
  session:close()
end)

test('the laser registers the press and scroll of a hand at activation', function()
  local session = testing.start { 'frame', 'bindings', 'theme', 'drops', 'focus', 'interaction', 'laser' }
  local listing = assert(session:observe(bindings.capability).service):list()
  local found: { [string]: bindings.Listed } = {}
  for _, listed in listing.bindings do
    found[listed.id] = listed
  end
  local press, scroll = assert(found['laser.press']), assert(found['laser.scroll'])
  expect.equal(press.refused, nil, 'the press is accepted')
  expect.equal(scroll.refused, nil, 'the scroll is accepted')
  expect.equal(assert(press.hands).label, 'Pinch on content', 'a pinch presses content')
  expect.equal(
    assert(scroll.hands).label,
    'Pinch drag on toolkit content that scrolls by dragging',
    'a pinch drag scrolls toolkit content'
  )
  session:close()
end)

return test
