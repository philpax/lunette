-- The shipped desktop's list of mouse and keyboard bindings, from the input that changes it to the text on the panel.
local testing = require '@testing'
local bindings = require '@lunette-contracts/bindings'
local uiHost = require '@lunette-contracts/ui-host'
local versionedFile = require '@lunette-plugins/storage/versioned-file'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local PANEL = 'desktop/bindings'
local f = physical.boot()

local function text(path: string): string?
  local node = f.ui:node(PANEL, path)
  return if node then node.props.text else nil
end

-- The rows that the panel shows, as `input: title`, by column title.
local function shown(): { [string]: { string } }
  local columns: { [string]: { string } } = {}
  for column = 1, 3 do
    local at = `body/columns/{column}`
    local rows: { string } = {}
    for row = 1, 40 do
      local input = text(`{at}/rows/{row}/input/text`)
      if input and input ~= ' ' then
        rows[#rows + 1] = `{input}: {text(`{at}/rows/{row}/title`)}`
      end
    end
    columns[assert(text(at .. '/title'), 'the panel has three columns')] = rows
  end
  return columns
end

local function has(column: string, row: string): boolean
  local rows = shown()[column]
  return rows ~= nil and table.find(rows, row) ~= nil
end

local function wait(seconds: number): ()
  for _ = 1, math.ceil(seconds / 0.05) do
    physical.step(0.05)
  end
end

local function visible(): boolean
  return f.ui:panel(PANEL) ~= nil and not (f.ui:panel(PANEL) :: any).dead
end

test('the list is open at the first start and shows what the mouse and keyboard do outside a manipulation', function()
  physical.focus(f, 'window')
  wait(0.2)
  expect.truthy(visible(), 'the panel is open')
  expect.truthy(has('MOUSE', 'Drag titlebar: Move'), 'a mouse gesture')
  expect.truthy(has('PANELS', 'Super+G: Move'), 'a chord that acts on a panel')
  expect.truthy(has('PANELS', 'Super+Arrows: Nudge the selection'), 'a chord that needs a selection')
  expect.truthy(has('SESSION', 'Super+M: Open the menu'), 'a chord that acts on the session')
  expect.truthy(has('SESSION', 'Super+Shift+Esc: Start or end capture'), 'the native capture chord')
  local count = 0
  for _, rows in shown() do
    for _, row in rows do
      count += 1
      expect.falsy(string.find(row, 'nil', 1, true), row .. ' has a title')
      expect.falsy(string.find(row, 'Look around', 1, true), 'a simulator binding is left out')
    end
  end
  expect.truthy(count >= 20, 'the panel lists the bindings')
  for column = 1, 3 do
    for row = 1, 40 do
      local at = `body/columns/{column}/rows/{row}/input`
      local space, input = f.ui:node(PANEL, at), f.ui:node(PANEL, at .. '/text')
      if space and input then
        expect.truthy(input.bounds.width <= space.bounds.width, `'{input.props.text}' fits beside its title`)
      end
    end
  end
end)

test('a titlebar drag shows only the keys that act on a drag, and its end brings the list back', function()
  local width, height = assert(f.ui:panel(PANEL)):size()
  physical.titlebar(f, 'window')
  physical.button(f, 1, true)
  wait(0.15)
  physical.step(0.01)
  expect.truthy(has('PANELS', 'Super+G: Move'), 'a press shorter than a drag changes nothing')
  physical.move(f, 10, 0)
  wait(0.4)
  expect.truthy(has('HOLD', 'Shift: Slow down'), 'a held modifier')
  expect.truthy(has('MOUSE', 'Wheel: Nearer or farther'), 'the wheel')
  expect.truthy(has('KEYS', 'Esc: Cancel'), 'the cancel key')
  expect.falsy(has('KEYS', 'X Y Z: Lock to an axis'), 'an axis key, which a drag ignores')
  expect.equal(text 'body/status/keys', 'Keys go to lunette', 'a manipulation takes every key')
  local after, tall = assert(f.ui:panel(PANEL)):size()
  expect.near(after, width, 1e-6, 'the panel keeps its width')
  expect.near(tall, height, 1e-6, 'and its height')
  physical.button(f, 1, false)
  wait(0.2)
  expect.truthy(has('PANELS', 'Super+G: Move'), 'the list is back')
end)

test('a keyboard move shows the axis and value keys', function()
  physical.focus(f, 'window')
  physical.chord(f, 'lgui', 'g')
  wait(0.4)
  expect.truthy(has('KEYS', 'X Y Z: Lock to an axis'), 'the axis keys')
  expect.truthy(has('KEYS', '0-9 - .: Type an exact amount'), 'the value keys')
  expect.truthy(has('MOUSE', 'Right click: Cancel'), 'the mouse button that cancels')
  expect.equal(text 'body/status/keys', 'Keys go to lunette', 'the move takes every key from the focused window')
  physical.press(f, 'escape')
  physical.release(f, 'escape')
  wait(0.2)
  expect.truthy(has('PANELS', 'Super+G: Move'), 'the list is back')
end)

test('a wheel notch that moves a panel leaves the list as it is', function()
  physical.focus(f, 'window')
  physical.press(f, 'lgui')
  physical.wheel(f, 1)
  for _ = 1, 20 do
    physical.step(0.05)
    expect.truthy(has('PANELS', 'Super+G: Move'), 'the list stays')
  end
  physical.release(f, 'lgui')
end)

test('the status line names what the keys go to and whether the devices are captured', function()
  physical.focus(f, 'window')
  wait(0.2)
  expect.equal(text 'body/status/keys', 'Keys go to Fixture window', 'the focused window')
  physical.point(f, 'mirror')
  wait(0.2)
  expect.equal(text 'body/status/keys', 'Keys go to the host desktop', 'a monitor mirror')
  expect.equal(text 'body/status/capture', 'Captured: Super+Shift+Esc gives them back to the host')
  f.native.changeCapture { change = 'ended', state = 'inactive', reason = 'chord' }
  wait(0.2)
  expect.equal(text 'body/status/capture', 'Not captured: the Capture button starts it')
  f.native.events.capture.status.listening = true
  wait(0.2)
  expect.equal(
    text 'body/status/capture',
    'Not captured: Super+Shift+Esc or the Capture button starts it',
    'the chord starts capture where lunette listens'
  )
  f.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  physical.step()
end)

test('the Capture button in the header ends capture with the mouse, and starts it with a controller', function()
  local requests = f.native.events.capture.requests
  local function button(): uiHost.Node
    return assert(f.ui:node(PANEL, 'header/band/capture'), 'the header has the button')
  end
  table.clear(requests)
  physical.focus(f, 'window')
  wait(0.2)
  expect.equal(button().props.active, true, 'it is lit while capture is active')
  physical.over(f, button())
  physical.click(f)
  expect.equal(table.concat(requests, ' '), 'stop', 'the mouse hands itself back')
  f.native.changeCapture { change = 'ended', state = 'inactive', reason = 'request' }
  wait(0.2)
  expect.equal(button().props.active, false, 'it is not lit then')
  f.ui:click(f.controls, PANEL, 'header/band/capture')
  expect.equal(table.concat(requests, ' '), 'stop start', 'a controller starts capture')
  f.controls:tracked('right', false)
  f.native.changeCapture { change = 'pending', state = 'pending', reason = 'held' }
  wait(0.2)
  expect.equal(button().props.active, true, 'a start that waits lights it')
  f.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  wait(0.2)
end)

test('Super+/ and the wrist menu close and open the list, and the desktop saves which it is', function()
  local function saved(): any
    local loaded = versionedFile.parse(assert(f.native.events.files['settings.saved']), 'settings.saved', 1)
    assert(loaded.kind == 'data', 'the file parses')
    return loaded.data.entries[PANEL]
  end
  physical.focus(f, 'window')
  physical.settle(f)
  physical.chord(f, 'lgui', '/')
  wait(0.2)
  expect.falsy(visible(), 'the chord closes it')
  expect.equal(saved().visible, false, 'and saves that it is closed')
  expect.equal(f.menu:invoke(PANEL).kind, 'invoked', 'the wrist menu has the action')
  wait(0.2)
  expect.truthy(visible(), 'the action opens it')
  expect.equal(saved(), nil, 'and saves that it is open, as configured')
  expect.truthy(has('PANELS', 'Super+G: Move'), 'with its content')
end)

test('a controller held at the waist points over the list at every titlebar ahead', function()
  local pose, width, height = nil :: Mat4?, 0, 0
  local panel = assert(f.ui:panel(PANEL))
  pose = f.ui:placed(panel:pose())
  width, height = panel:size()
  -- Where the ray from the hand meets the panel's plane, in the panel's own coordinates.
  local inverse = lovr.math.newMat4(pose):invert()
  for _, ahead in { 0.2, 0.3, 0.4 } do
    for _, drop in { 0.35, 0.45, 0.55 } do
      local hand = vector.pack(inverse:mul(0, 1.5 - drop, -ahead))
      local titlebar = vector.pack(inverse:mul(0, 1.5 - 0.445, -1.6))
      local along = hand.z / (hand.z - titlebar.z)
      local y = hand.y + (titlebar.y - hand.y) * along
      expect.truthy(along < 0 or along > 1 or math.abs(y) > height / 2, `a hand {ahead} m ahead and {drop} m down`)
    end
  end
  expect.truthy(width > 2 * height, 'the list is wide rather than tall')
end)

return test
