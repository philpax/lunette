-- The shipped desktop's list of mouse and keyboard bindings, from the input that changes it to the text on the panel.
local testing = require '@testing'
local bindings = require '@lunette-contracts/bindings'
local uiHost = require '@lunette-contracts/ui-host'
local workspaces = require '@lunette-contracts/workspaces'
local versionedFile = require '@lunette-plugins/storage/versioned-file'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local PANEL = 'desktop/bindings'
local SESSION = 'CURSOR AND SESSION'
local HERE = 'THIS PANEL'
local MOVE = 'Move: Super+drag, Super+G'
local MOVE_FROM_TITLEBAR = 'Move: Super+drag, Drag titlebar, Super+G'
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

-- Long enough for the list to follow the cursor.
local function settle(): ()
  wait(0.6)
end

test('the list is open at the first start and shows what works on the panel under the cursor', function()
  physical.focus(f, 'window')
  settle()
  expect.truthy(visible(), 'the panel is open')
  expect.equal(shown()[HERE][1], MOVE, 'the action with the most ways to do it comes first, without its variants')
  expect.truthy(has(HERE, 'Scale: Super+Shift+wheel, Super+S'), 'the mouse before the keys')
  expect.truthy(has(HERE, 'Select: Super+click'), 'the way to start a selection')
  expect.truthy(
    has(SESSION, 'Open the menu: Super+M'),
    'an action on the session, without the way that needs empty space'
  )
  local count = 0
  for _, rows in shown() do
    for _, row in rows do
      count += 1
      expect.falsy(string.find(row, 'nil', 1, true), row .. ' has a title')
      expect.falsy(string.find(row, 'Look around', 1, true), 'a simulator binding is left out')
    end
  end
  expect.truthy(count >= 12, 'the panel lists the bindings')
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

test('the list follows what the cursor is on', function()
  physical.away(f)
  settle()
  local rows = shown()
  expect.truthy(rows['EVERYTHING HERE'], 'empty space acts on every panel')
  expect.truthy(has('EVERYTHING HERE', 'Select all: Super+A'), 'and selects every panel')
  expect.falsy(has('EVERYTHING HERE', 'Close: Super+Q'), 'nothing there closes')
  expect.truthy(has(SESSION, 'Open the menu: Right click in space, Super+M'), 'the click that opens the menu there')
  physical.titlebar(f, 'window')
  settle()
  expect.truthy(has(HERE, MOVE_FROM_TITLEBAR), 'a titlebar can be dragged')
  expect.truthy(has(HERE, "Open the panel's menu: Right click titlebar"), 'and has a menu')
  physical.point(f, 'window')
  settle()
  expect.truthy(has(HERE, MOVE), 'which the content of the window cannot')
  expect.falsy(has(SESSION, 'Lock mouse to a mirror: Super+P'), 'a window locks no mouse')
  physical.point(f, 'mirror')
  settle()
  expect.truthy(has(SESSION, 'Lock mouse to a mirror: Super+P'), 'a mirror does')
  expect.truthy(has(SESSION, 'Give lunette the next key: Super+Space'), 'and needs the leader first')
  physical.point(f, 'window')
  settle()
  expect.falsy(has(SESSION, 'Give lunette the next key: Super+Space'), 'which a window does not')
end)

test('the selection shows its actions only while there is one', function()
  local function mentions(word: string): boolean
    for _, rows in shown() do
      for _, row in rows do
        if string.find(row, word, 1, true) then
          return true
        end
      end
    end
    return false
  end
  physical.point(f, 'window')
  settle()
  for _, word in { 'selection', 'Select all', 'Select none' } do
    expect.falsy(mentions(word), `'{word}' needs a selection`)
  end
  assert(f.selection:replace {
    assert(f.interaction:targetFor(f.panels.window)),
    assert(f.interaction:targetFor(f.panels.other)),
  })
  settle()
  expect.truthy(has('THE SELECTION', 'Nudge the selection: Super+Arrows, Super+PgUp/Dn'), 'the keys that move it')
  expect.truthy(has('THE SELECTION', 'Toggle in the selection: Super+Shift+click'), 'the click that changes it')
  expect.truthy(has('THE SELECTION', 'Select none: Super+Shift+A'), 'and the way out')
  expect.falsy(mentions 'Switch workspace: Super+PgUp/Dn', 'a key that nudges does not switch')
  physical.point(f, 'mirror')
  settle()
  expect.truthy(shown()[HERE], 'a panel outside the selection is its own subject')
  f.selection:clear()
  settle()
  expect.falsy(mentions 'Select none', 'and the rows go with the selection')
end)

test('undo, redo, and a name for the workspace show while there is something to do', function()
  local ws = f.owner:require(workspaces.capability)
  physical.point(f, 'window')
  settle()
  expect.falsy(has(SESSION, 'Redo: Super+Shift+Z'), 'nothing is undone')
  physical.chord(f, 'lgui', 'g')
  physical.type(f, '0.1')
  physical.chord(f, 'return')
  settle()
  expect.truthy(has(SESSION, 'Undo: Super+Z'), 'a move can be undone')
  physical.chord(f, 'lgui', 'z')
  settle()
  expect.truthy(has(SESSION, 'Redo: Super+Shift+Z'), 'and then done again')
  expect.falsy(has(SESSION, 'Name workspace: Super+N'), 'the workspace has a name')
  local main = ws:active().id
  ws:create()
  settle()
  expect.truthy(has(SESSION, 'Name workspace: Super+N'), 'an unnamed one takes a name')
  ws:activate(main)
  settle()
end)

test('the open cube shows its own keys and no others', function()
  physical.point(f, 'window')
  physical.chord(f, 'lgui', 'o')
  wait(1)
  local rows = shown()
  expect.equal(
    table.concat(rows.PRESS, '; '),
    'Cancel: Esc; Move the cube cursor: Arrows WASD PgUp/Dn; Choose the tile: Enter'
  )
  expect.equal(#rows.HOLD, 0, 'nothing that only a moving panel takes')
  physical.chord(f, 'escape')
  settle()
  physical.chord(f, 'lgui', 'g')
  wait(0.4)
  expect.falsy(has('PRESS', 'Choose the tile: Enter'), 'and a move shows none of them')
  physical.chord(f, 'escape')
  settle()
end)

test('the list keeps still while the cursor crosses something or a button is held', function()
  physical.point(f, 'window')
  settle()
  local _, height = assert(f.ui:panel(PANEL)):size()
  physical.away(f)
  physical.point(f, 'window')
  expect.truthy(shown()[HERE], 'a crossing leaves it as it is')
  settle()
  expect.truthy(has(HERE, MOVE), 'the same rows')
  local _, after = assert(f.ui:panel(PANEL)):size()
  expect.near(after, height, 1e-6, 'and the panel its size')
end)

test('a titlebar drag shows only the keys that act on a drag, and its end brings the list back', function()
  physical.titlebar(f, 'window')
  settle()
  local width, height = assert(f.ui:panel(PANEL)):size()
  physical.button(f, 1, true)
  wait(0.15)
  physical.step(0.01)
  expect.truthy(has(HERE, MOVE_FROM_TITLEBAR), 'a press shorter than a drag changes nothing')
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
  settle()
  expect.truthy(has(HERE, MOVE_FROM_TITLEBAR), 'the list is back')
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
  settle()
  expect.truthy(has(HERE, MOVE), 'the list is back')
end)

test('a wheel notch that moves a panel leaves the list as it is', function()
  physical.focus(f, 'window')
  settle()
  physical.press(f, 'lgui')
  physical.wheel(f, 1)
  for _ = 1, 20 do
    physical.step(0.05)
    expect.truthy(has(HERE, MOVE), 'the list stays')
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
  settle()
  expect.truthy(has(HERE, MOVE), 'with its content')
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
  expect.equal(lit(), '', 'a plain scroll, which the list leaves out')
  wait(0.8)
  physical.titlebar(f, 'window')
  settle()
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
