-- Covers the pointer on a toolkit panel: no cursor before the mouse moves, a click and the wheel on the node
-- under the cursor, which input drives a headset session, the idle timeout, and the presses that capture's end
-- cancels.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local toolkit = require './support/toolkit'
local expect = testing.expect

local test = testing.suite()

local frame = toolkit.frame

test(
  'before the mouse moves its seat exists, for clients that start then, and it hovers nothing and draws no cursor',
  function()
    local scene = toolkit.boot()
    lovr.mousepressed(0, 0, 1)
    frame(scene)
    lovr.mousereleased(0, 0, 1)
    lovr.wheelmoved(0, 1)
    frame(scene)
    expect.equal(toolkit.mouseSeats(scene), 1, 'the mouse seat')
    expect.equal(#toolkit.spheres(scene), 0, 'no cursor')
    expect.equal(#scene.log, 0, 'the button sees no event')
    expect.equal(scene.activations, 0, 'no activation')

    -- A click made before the pointer exists never reaches it, even at the first movement.
    local observed = assert(scene.state.fixture.session):observe(interaction.capability)
    local presses = 0
    assert(observed.service):onPress(assert(observed.context), {
      run = function(_surface: any)
        presses += 1
      end,
    })
    lovr.mousepressed(0, 0, 1)
    lovr.mousereleased(0, 0, 1)
    toolkit.moveTo(scene, 'go')
    frame(scene)
    expect.equal(presses, 0, 'the pointer presses nothing')
    expect.equal(scene.activations, 0, 'the earlier click activates nothing')
    scene.state.fixture:close()
  end
)

test('a mouse move, press, and release activate the button under the cursor', function()
  local scene = toolkit.boot()
  toolkit.moveTo(scene, 'go')
  expect.equal(toolkit.mouseSeats(scene), 1, 'the first movement makes no other seat')
  local cursor = assert(toolkit.cursorPoint(scene), 'the cursor draws')
  local node = assert(scene.state.panel:find 'go')
  local nx, ny, nz = node:pose():getPosition()
  expect.near(cursor.x, nx, 0.002, 'the cursor sits on the button horizontally')
  expect.near(cursor.y, ny, 0.002, 'the cursor sits on the button vertically')
  expect.near(cursor.z, nz, 0.01, 'the cursor sits at the button depth')

  lovr.mousepressed(400, 300, 1)
  frame(scene)
  lovr.mousereleased(400, 300, 1)
  frame(scene)
  expect.equal(scene.activations, 1, 'one activation')
  local sequence = table.concat(scene.log, ' ')
  expect.truthy(string.find(sequence, 'go:hover-enter go:press go:release go:activate', 1, true), sequence)

  -- A click that starts and ends between two frames still presses and releases.
  lovr.mousepressed(400, 300, 1)
  lovr.mousereleased(400, 300, 1)
  frame(scene)
  frame(scene)
  expect.equal(scene.activations, 2, 'a quick click activates')
  scene.state.fixture:close()
end)

test('the wheel scrolls the node under the cursor by the scroll scale', function()
  local scene = toolkit.boot()
  toolkit.moveTo(scene, 'wheel')
  lovr.wheelmoved(0, 2)
  frame(scene)
  expect.equal(#scene.scrolls, 1, 'one scroll')
  expect.near(scene.scrolls[1][1], 0, 1e-6, 'no horizontal scroll')
  expect.near(scene.scrolls[1][2], -60, 1e-6, 'two units up scroll sixty millimetres up')
  frame(scene)
  expect.equal(#scene.scrolls, 1, 'the wheel scrolls once')
  scene.state.fixture:close()
end)

test('by default a headset session takes no input from the desktop window, but takes captured input', function()
  local scene = toolkit.boot {}
  lovr.mousemoved(400, 300, 0, 0)
  lovr.mousepressed(400, 300, 1)
  lovr.mousereleased(400, 300, 1)
  frame(scene)
  frame(scene)
  expect.equal(toolkit.mouseSeats(scene), 1, 'the mouse seat')
  expect.equal(#toolkit.spheres(scene), 0, 'no cursor')
  expect.equal(scene.activations, 0, 'the click reaches nothing')

  local native = scene.state.fixture.native
  native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  toolkit.moveTo(scene, 'go', function(dx: number, dy: number)
    native.captureMouse { kind = 'move', x = dx, y = dy, dx = dx, dy = dy }
  end)
  native.captureMouse { kind = 'press', x = 0, y = 0, button = 1 }
  frame(scene)
  native.captureMouse { kind = 'release', x = 0, y = 0, button = 1 }
  frame(scene)
  expect.equal(scene.activations, 1, 'a captured click activates the button')
  scene.state.fixture:close()
end)

test('in a headset session the cursor withdraws after a while without mouse input, and returns where it was', function()
  local scene = toolkit.boot()
  toolkit.moveTo(scene, 'go')
  local before = assert(toolkit.cursorPoint(scene), 'the cursor shows after a move')
  local button = assert(scene.state.panel:find 'go')
  expect.truthy(button.state.hovered, 'and hovers the button')
  scene.state.fixture:step(2)
  frame(scene)
  expect.equal(#toolkit.spheres(scene), 2, 'the cursor and its outline stay during a short pause')
  scene.state.fixture:step(2)
  frame(scene)
  expect.equal(#toolkit.spheres(scene), 0, 'the cursor withdraws after the idle timeout')
  expect.falsy(button.state.hovered, 'and stops hovering')
  lovr.mousemoved(400, 300, 0, 0)
  frame(scene)
  local after = assert(toolkit.cursorPoint(scene), 'the next mouse input brings it back')
  expect.near(vector.magnitude(after - before), 0, 1e-6, 'where it was')
  scene.state.fixture:close()
end)

test('a button held through the idle timeout keeps the cursor and its press', function()
  local scene = toolkit.boot()
  toolkit.moveTo(scene, 'go')
  lovr.mousepressed(400, 300, 1)
  frame(scene)
  local node = assert(scene.state.panel:find 'go')
  expect.truthy(node.state.pressed, 'the press holds the button')
  scene.state.fixture:step(4)
  frame(scene)
  expect.equal(#toolkit.spheres(scene), 2, 'the cursor stays while the button is held')
  expect.truthy(node.state.pressed, 'and the press is not cancelled')
  lovr.mousereleased(400, 300, 1)
  frame(scene)
  expect.equal(scene.activations, 1, 'the release activates the button')
  scene.state.fixture:step(4)
  frame(scene)
  expect.equal(#toolkit.spheres(scene), 0, 'once released, the cursor withdraws after the idle timeout')
  scene.state.fixture:close()
end)

test('capture ending with a captured button held cancels its press, and the next press works', function()
  local scene = toolkit.boot()
  local native = scene.state.fixture.native
  native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  toolkit.moveTo(scene, 'go', function(dx: number, dy: number)
    native.captureMouse { kind = 'move', x = dx, y = dy, dx = dx, dy = dy }
  end)
  native.captureMouse { kind = 'press', x = 0, y = 0, button = 1 }
  frame(scene)
  local node = assert(scene.state.panel:find 'go')
  expect.truthy(node.state.pressed, 'the captured press holds the button')
  table.clear(scene.log)

  native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'secure-desktop' }
  frame(scene)
  frame(scene)
  expect.falsy(node.state.pressed, 'no button stays pressed')
  local sequence = table.concat(scene.log, ' ')
  expect.truthy(string.find(sequence, 'go:cancel', 1, true), sequence)
  expect.falsy(string.find(sequence, 'go:release', 1, true), sequence)
  expect.equal(scene.activations, 0, 'the cancelled press activates nothing')

  lovr.mousepressed(400, 300, 1)
  frame(scene)
  lovr.mousereleased(400, 300, 1)
  frame(scene)
  expect.equal(scene.activations, 1, 'the next press and release activate the button')
  scene.state.fixture:close()
end)

test('a captured press that capture ends before the next frame never reaches content', function()
  local scene = toolkit.boot()
  local native = scene.state.fixture.native
  native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  toolkit.moveTo(scene, 'go', function(dx: number, dy: number)
    native.captureMouse { kind = 'move', x = dx, y = dy, dx = dx, dy = dy }
  end)
  native.captureMouse { kind = 'press', x = 0, y = 0, button = 1 }
  native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'stall' }
  frame(scene)
  frame(scene)
  local sequence = table.concat(scene.log, ' ')
  expect.falsy(string.find(sequence, 'go:press', 1, true), sequence)
  expect.equal(scene.activations, 0, 'nothing activates')
  scene.state.fixture:close()
end)

return test
