-- The shipped desktop's list of mouse and keyboard bindings, from the input that changes it to the text on the panel.
local testing = require '@testing'
local bindings = require '@lunette-contracts/bindings'
local uiHost = require '@lunette-contracts/ui-host'
local versionedFile = require '@lunette-plugins/storage/versioned-file'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local PANEL = 'desktop/bindings'
local SESSION = 'CURSOR AND SESSION'
local MOVE = 'Move: Super+drag, Super+Shift+drag, Drag titlebar, Super+G'
local f = physical.boot()

local function text(path: string): string?
  local node = f.ui:node(PANEL, path)
  return if node then node.props.text else nil
end

-- The actions that the panel shows, as `title: input, input`, by column title.
local function shown(): { [string]: { string } }
  local columns: { [string]: { string } } = {}
  for column = 1, 2 do
    local at = `body/columns/{column}`
    local actions: { string } = {}
    for line = 1, 40 do
      local title, input = text(`{at}/lines/{line}/title/text`), text(`{at}/lines/{line}/input/text`)
      if title and title ~= ' ' then
        actions[#actions + 1] = `{title}: {input}`
      elseif input and input ~= ' ' then
        actions[#actions] ..= `, {input}`
      end
    end
    columns[assert(text(at .. '/title'), 'the panel has two columns')] = actions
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
  expect.truthy(has('PANELS', MOVE), 'one action has all of its inputs')
  expect.equal(shown()['PANELS'][1], MOVE, 'and those with the most inputs come first')
  expect.truthy(has('PANELS', 'Scale: Super+Shift+wheel, Drag corner dot, Super+S'), 'the mouse before the keys')
  expect.truthy(has('PANELS', 'Fit more or less: Shift+drag dot'), 'the same drag with Shift')
  expect.truthy(has('PANELS', 'Nudge the selection: Super+Arrows'), 'a chord that needs a selection')
  expect.truthy(has('PANELS', 'Select panel: Super+click'), 'the mouse selection gesture')
  expect.truthy(has('PANELS', 'Toggle panel selection: Super+Shift+click'), 'the additive mouse gesture')
  expect.truthy(has(SESSION, 'Select all: Super+A'), 'the Select all chord')
  expect.truthy(has(SESSION, 'Select none: Super+Shift+A'), 'the Select none chord')
  expect.truthy(has(SESSION, 'Open the menu: Right click in space, Super+M'), 'an action on the session')
  expect.truthy(has(SESSION, 'Start or end capture: Super+Shift+Esc'), 'the native capture chord')
  local count = 0
  for _, rows in shown() do
    for _, row in rows do
      count += 1
      expect.falsy(string.find(row, 'nil', 1, true), row .. ' has a title')
      expect.falsy(string.find(row, 'Look around', 1, true), 'a simulator binding is left out')
    end
  end
  expect.truthy(count >= 18, 'the panel lists the bindings')
  for column = 1, 2 do
    for line = 1, 40 do
      for _, part in { 'title', 'input' } do
        local at = `body/columns/{column}/lines/{line}/{part}`
        local space, words = f.ui:node(PANEL, at), f.ui:node(PANEL, at .. '/text')
        if space and words then
          expect.truthy(words.bounds.width <= space.bounds.width, `'{words.props.text}' fits its cell`)
        end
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
  expect.truthy(has('PANELS', MOVE), 'a press shorter than a drag changes nothing')
  physical.move(f, 10, 0)
  wait(0.4)
  expect.truthy(has('HOLD', 'Slow down: Shift'), 'a held modifier')
  expect.truthy(has('PRESS', 'Nearer or farther: Wheel'), 'the wheel')
  expect.truthy(has('PRESS', 'Cancel: Esc'), 'the cancel key')
  expect.falsy(has('PRESS', 'Lock to an axis: X Y Z'), 'an axis key, which a drag ignores')
  expect.equal(text 'body/status/keys', 'Keys go to lunette', 'a manipulation takes every key')
  local after, tall = assert(f.ui:panel(PANEL)):size()
  expect.near(after, width, 1e-6, 'the panel keeps its width')
  expect.near(tall, height, 1e-6, 'and its height')
  physical.button(f, 1, false)
  wait(0.2)
  expect.truthy(has('PANELS', MOVE), 'the list is back')
end)

test('a keyboard move shows the axis and value keys', function()
  physical.focus(f, 'window')
  physical.chord(f, 'lgui', 'g')
  wait(0.4)
  expect.truthy(has('PRESS', 'Lock to an axis: X Y Z'), 'the axis keys')
  expect.truthy(has('PRESS', 'Type an exact amount: 0-9 - .'), 'the value keys')
  expect.truthy(has('PRESS', 'Cancel: Right click, Esc'), 'the key and the mouse button that cancel')
  expect.equal(text 'body/status/keys', 'Keys go to lunette', 'the move takes every key from the focused window')
  physical.press(f, 'escape')
  physical.release(f, 'escape')
  wait(0.2)
  expect.truthy(has('PANELS', MOVE), 'the list is back')
end)

test('a wheel notch that moves a panel leaves the list as it is', function()
  physical.focus(f, 'window')
  physical.press(f, 'lgui')
  physical.wheel(f, 1)
  for _ = 1, 20 do
    physical.step(0.05)
    expect.truthy(has('PANELS', MOVE), 'the list stays')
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
  expect.truthy(has('PANELS', MOVE), 'with its content')
end)

-- The lines whose input lights, as `title: input`, and the titles that light without an input of their own.
local function lit(): string
  local found: { string } = {}
  for column = 1, 2 do
    local title = ''
    for line = 1, 40 do
      local at = `body/columns/{column}/lines/{line}`
      local name, input = f.ui:node(PANEL, at .. '/title/text'), f.ui:node(PANEL, at .. '/input/text')
      if name and input then
        title = if name.props.text ~= ' ' then name.props.text else title
        if input.props.color == 'accent' then
          found[#found + 1] = `{title}: {input.props.text}`
        elseif name.props.color == 'accent' then
          found[#found + 1] = title
        end
      end
    end
  end
  return table.concat(found, ', ')
end

test('an action and its input light up while the user uses it, and for a moment after', function()
  physical.focus(f, 'window')
  wait(1)
  expect.equal(lit(), '', 'nothing lights at rest')
  physical.press(f, 'lgui')
  physical.run(f, 3)
  expect.equal(lit(), '', 'nor while only the modifier is held')
  physical.press(f, 'f')
  physical.run(f, 3)
  expect.equal(lit(), 'Find the cursor: Super+F', 'a chord')
  physical.release(f, 'f')
  physical.release(f, 'lgui')
  wait(0.3)
  expect.equal(lit(), 'Find the cursor: Super+F', 'which stays long enough to be read')
  wait(0.4)
  expect.equal(lit(), '', 'and then goes')
  physical.wheel(f, 1)
  physical.run(f, 3)
  expect.equal(lit(), 'Scroll: Wheel', 'the wheel over a window')
  wait(0.8)
  physical.titlebar(f, 'window')
  wait(0.1)
  physical.button(f, 1, true)
  physical.run(f, 3)
  expect.equal(lit(), '', 'a press on a titlebar is no drag yet')
  physical.move(f, 10, 0)
  physical.run(f, 3)
  expect.equal(lit(), 'Move, Move: Drag titlebar', 'a further input of an action lights its title too')
  physical.button(f, 1, false)
  wait(1)
  physical.type(f, 'f')
  expect.equal(lit(), '', 'a key for the window lights nothing')
end)

test('a chord that the host desktop takes lights nothing', function()
  physical.point(f, 'mirror')
  physical.settle(f)
  physical.click(f)
  wait(1)
  physical.chord(f, 'lgui', 'f')
  physical.run(f, 3)
  expect.truthy(string.find(physical.received(f), 'mirror +f', 1, true), 'the mirror has the chord')
  expect.equal(lit(), '', 'over a mirror')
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
  expect.truthy(width > height, 'the list is wide rather than tall')
end)

return test
