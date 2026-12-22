-- Boots the shipped desktop with a window, a mirrored monitor, and another window, captures the physical keyboard and
-- mouse as the native layer does, and records what each client and the host receive. A test types and points through
-- LÖVR's callbacks, and reads `f.log`, whose lines name the sink and the event, such as `mirror +r`.
local testing = require '@testing'
local adapter = require '@lunette-plugin/adapter'
local desktop = require '@lunette-desktop'
local keys = require '@lunette-contracts/keys'
local focus = require '@lunette-contracts/focus'
local interaction = require '@lunette-contracts/interaction'
local panels = require '@lunette-contracts/panels'
local menu = require '@lunette-contracts/menu'
local notifications = require '@lunette-contracts/notifications'
local workspaceFrame = require '@lunette-contracts/workspace-frame'
local uiPanels = require '@testing/ui-panels'
local vrUi = require '@testing/vr-ui'
local wristMenu = require '@testing/wrist-menu'

local physical = {}

export type Name = 'window' | 'other' | 'mirror'

export type Fixture = {
  native: testing.Native,
  log: { string },
  held: { KeyCode },
  -- The panels by name, facing the head side by side: `window` ahead, `mirror` to its right, and `other` to its left.
  panels: { [string]: panels.Panel },
  window: any,
  monitor: any,
  focus: focus.Service,
  interaction: interaction.Service,
  menu: menu.Service,
  notifications: notifications.Service,
  frames: workspaceFrame.Service,
  -- Both controllers, which are untracked at first, and the toolkit panels that they point at.
  controls: vrUi.Fixture,
  ui: uiPanels.Recorder,
  owner: adapter.Context,
}

-- The LÖVR name of each evdev code that the tests press.
local NAMES: { [number]: string } = {}
for _, pair in
  {
    { 'leftMeta', 'super' },
    { 'leftCtrl', 'ctrl' },
    { 'leftShift', 'shift' },
    { 'leftAlt', 'alt' },
    { 'space', 'space' },
    { 'enter', 'return' },
    { 'escape', 'escape' },
    { 'left', 'left' },
    { 'right', 'right' },
    { 'up', 'up' },
    { 'down', 'down' },
  }
do
  NAMES[(keys.CODES :: any)[pair[1]]] = pair[2]
end
for digit = 0, 9 do
  NAMES[(keys.CODES :: any)['digit' .. digit]] = tostring(digit)
end
for letter = string.byte 'a', string.byte 'z' do
  local name = string.char(letter)
  NAMES[(keys.CODES :: any)[name]] = name
end

local function record(f: Fixture, name: string, sink: any): ()
  local function add(line: string): boolean
    table.insert(f.log, name .. ' ' .. line)
    return true
  end
  function sink.key(_self: any, code: number, pressed: boolean): boolean
    return add((if pressed then '+' else '-') .. (NAMES[code] or tostring(code)))
  end
  function sink.setModifiers(_self: any, modifiers: { string }?): boolean
    return add('modifiers ' .. table.concat(modifiers or {}, ','))
  end
  function sink.typeText(_self: any, text: string): boolean
    return add('text ' .. text)
  end
  function sink.button(_self: any, button: string, pressed: boolean): boolean
    return add((if pressed then '+' else '-') .. button .. ' button')
  end
  function sink.scroll(_self: any): boolean
    return add 'wheel'
  end
  function sink.moveRelative(_self: any): boolean
    return add 'motion'
  end
end

-- `captured` is false for a session in which capture has not started, so no mouse or keyboard reaches it.
function physical.boot(options: { read captured: boolean? }?): Fixture
  local native = testing.native()
  local f: Fixture = { native = native, log = {}, held = {}, panels = {} } :: any
  native.events.headPose:set(lovr.math.newMat4():translate(0, 1.5, 0))
  local monitor = native.newMonitor 'DP-1'
  native.events.monitors[monitor.id] = monitor
  local service: panels.Service
  f.ui = uiPanels.new(function(): Mat4
    return f.frames:current()
  end)
  f.controls = vrUi.attach(native)
  desktop.run {
    patches = {
      { id = 'ui-host', definition = f.ui.definition },
      {
        insert = {
          id = 'testing/observer',
          definition = adapter.define {
            name = 'testing/observer',
            requires = {
              focus.capability,
              interaction.capability,
              panels.capability,
              menu.capability,
              notifications.capability,
              workspaceFrame.capability,
            },
            init = function(context: adapter.Context): ()
              f.owner = context
              f.focus = context:require(focus.capability)
              f.interaction = context:require(interaction.capability)
              f.menu = context:require(menu.capability)
              f.notifications = context:require(notifications.capability)
              f.frames = context:require(workspaceFrame.capability)
              service = context:require(panels.capability)
            end,
          },
        },
      },
    },
  }
  lovr.load()
  local window, other = native.newWindow(1), native.newWindow(2, 'editor')
  native.events.windows = { window, other }
  for _, opened in native.events.windows do
    native.emit('onWindowOpened', { window = opened })
  end
  record(f, 'window', window.sink)
  record(f, 'other', other.sink)
  record(f, 'mirror', monitor.sink)
  f.window, f.monitor = window, monitor
  physical.step()
  for name, source: any in { window = window, other = other, mirror = monitor } do
    f.panels[name] = assert(service:forSource(source), name .. ' has a panel')
  end
  for name, x in { other = -0.9, window = 0, mirror = 0.9 } do
    local panel = f.panels[name]
    panel:setSize(0.8, nil)
    panel:setPose(lovr.math.newMat4():translate(x, 1.5, -1))
  end
  if options == nil or options.captured ~= false then
    native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
    physical.move(f, 1, 0)
    physical.move(f, -1, 0)
  end
  return f
end

function physical.step(dt: number?): ()
  lovr.update(dt or 0.016)
end

local function modifiers(f: Fixture): testing.CaptureModifiers
  local function down(...: KeyCode): boolean
    for _, key in { ... } do
      if table.find(f.held, key) then
        return true
      end
    end
    return false
  end
  return {
    shift = down('lshift', 'rshift'),
    control = down('lctrl', 'rctrl'),
    alt = down('lalt', 'ralt'),
    super = down('lgui', 'rgui'),
  }
end

-- Presses keys in order, each with the text that the native layer makes from it, which is none for a command chord.
function physical.press(f: Fixture, ...: KeyCode): ()
  for _, key in { ... } do
    table.insert(f.held, key)
    local state = modifiers(f)
    f.native.captureKey(key, 'press', state)
    if #key == 1 and not (state.control or state.alt or state.super) then
      f.native.captureText(if state.shift then string.upper(key) else key, state)
    end
  end
end

function physical.release(f: Fixture, ...: KeyCode): ()
  for _, key in { ... } do
    table.remove(f.held, assert(table.find(f.held, key), key .. ' is held'))
    f.native.captureKey(key, 'release', modifiers(f))
  end
end

-- Presses keys together and releases them in the opposite order, across frames, as a chord is typed.
function physical.chord(f: Fixture, ...: KeyCode): ()
  local pressed = { ... }
  physical.press(f, ...)
  physical.step()
  for index = #pressed, 1, -1 do
    physical.release(f, pressed[index])
  end
  physical.step()
end

function physical.type(f: Fixture, text: string): ()
  for index = 1, #text do
    physical.chord(f, string.sub(text, index, index) :: any)
  end
end

local at = 0
function physical.move(f: Fixture, dx: number, dy: number): ()
  at += dx
  f.native.captureMouse { kind = 'move', x = at, y = 0, dx = dx, dy = dy }
  physical.step()
end

function physical.button(f: Fixture, button: number, pressed: boolean): ()
  f.native.captureMouse { kind = if pressed then 'press' else 'release', x = at, y = 0, button = button }
end

function physical.click(f: Fixture, button: number?): ()
  physical.button(f, button or 1, true)
  physical.step()
  physical.button(f, button or 1, false)
  physical.step()
end

function physical.wheel(f: Fixture, detents: number): ()
  f.native.captureMouse { kind = 'wheel', dx = 0, dy = detents }
  physical.step()
end

-- Moves the mouse sideways until the cursor rests on the content of a panel.
function physical.point(f: Fixture, name: Name): ()
  local wanted = f.panels[name]
  local hovered = f.interaction:hoveredBy 'mouse'
  if (hovered :: any) == wanted then
    return
  end
  local order: { [string]: number } = { other = 1, window = 2, mirror = 3 }
  local from = 2
  for known, panel in f.panels do
    if (hovered :: any) == panel then
      from = order[known]
    end
  end
  local step = if order[name] >= from then 45 else -45
  for _ = 1, 80 do
    if (f.interaction:hoveredBy 'mouse' :: any) == wanted then
      physical.move(f, step, 0)
      return
    end
    physical.move(f, step, 0)
  end
  error('the cursor never reached ' .. name, 2)
end

-- Moves the cursor up until it rests on nothing.
function physical.away(f: Fixture): ()
  for _ = 1, 40 do
    physical.move(f, 0, -45)
    if f.interaction:hoveredBy 'mouse' == nil then
      return
    end
  end
  error('the cursor never left the panels', 2)
end

-- Clicks a panel's content to focus it, and forgets what the sinks received so far.
function physical.focus(f: Fixture, name: Name): ()
  physical.point(f, name)
  physical.click(f)
  physical.settle(f)
end

function physical.settle(f: Fixture): ()
  table.clear(f.log)
end

function physical.received(f: Fixture): string
  return table.concat(f.log, ', ')
end

-- Moves the cursor from a panel's content down to a part of its titlebar that a press grabs. A titlebar lays itself out
-- when it is drawn.
function physical.titlebar(f: Fixture, name: Name): ()
  physical.point(f, name)
  for _ = 1, 2 do
    lovr.draw(f.native.events.pass :: any)
    physical.step()
  end
  for _ = 1, 80 do
    local hovered: any = f.interaction:hoveredBy 'mouse'
    local pointer: any = f.interaction:pointerOf 'mouse'
    if hovered and hovered ~= f.panels[name] and hovered.triggerGrabs then
      if hovered:triggerGrabs(pointer.hitX, pointer.hitY) then
        return
      end
      -- A control on the titlebar takes its own press.
      physical.move(f, -10, 0)
    else
      physical.move(f, 0, 10)
    end
  end
  error('the cursor never reached the titlebar of ' .. name, 2)
end

function physical.position(f: Fixture, name: Name): vector
  return vector.pack(f.panels[name].pose:getPosition())
end

-- How far a panel has turned anticlockwise about its front, as the user sees it, in degrees.
function physical.turn(f: Fixture, name: Name): number
  local x, y = f.panels[name].pose:mul(0, 1, 0, 0)
  return math.deg(math.atan2(-x, y))
end

-- Runs frames of a 72 Hz headset.
function physical.run(f: Fixture, frames: number): ()
  for _ = 1, frames do
    f.controls:step(1 / 72)
    lovr.math.drain()
  end
end

-- Points the right controller from a runtime-space position at a runtime-space point.
function physical.aim(f: Fixture, from: vector, at: vector): ()
  local up = vector.create(f.frames:current():mul(0, 1, 0, 0))
  f.controls:tracked('right', true)
  f.controls:pose('right', lovr.math.newMat4():target(from, at, up))
end

-- Runs an action of the wrist menu with the right controller, and lowers both hands.
function physical.act(f: Fixture, id: string): ()
  wristMenu.run(f.controls, f.ui, id)
  f.controls:tracked('left', false)
  physical.run(f, 1)
end

-- The body of each notification since the last call, in order.
function physical.notices(f: Fixture): string
  local bodies: { string } = {}
  for _, entry in f.notifications.history:get() do
    table.insert(bodies, entry.notification.body or entry.notification.title)
  end
  f.notifications:clearHistory()
  return table.concat(bodies, ' ')
end

-- Whether the desktop draws a line of text with these words.
function physical.shows(f: Fixture, words: string): boolean
  table.clear(f.native.events.draw)
  lovr.draw(f.native.events.pass :: any)
  for _, call in f.native.events.draw do
    if call[1] == 'text' and call[2] == words then
      return true
    end
  end
  return false
end

function physical.close(_f: Fixture): ()
  lovr.quit()
end

return physical
