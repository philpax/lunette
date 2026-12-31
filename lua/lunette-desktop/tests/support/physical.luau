-- Boots the shipped desktop with a window, a mirrored monitor, and another window, captures the physical keyboard and
-- mouse as the native layer does, and records what each client and the host receive. A test types and points through
-- LÖVR's callbacks, and reads `f.log`, whose lines name the sink and the event, such as `mirror +r`.
local testing = require '@testing'
local adapter = require '@lunette-plugin/adapter'
local desktop = require '@lunette-desktop'
local keys = require '@lunette-contracts/keys'
local focus = require '@lunette-contracts/focus'
local history = require '@lunette-contracts/history'
local interaction = require '@lunette-contracts/interaction'
local selection = require '@lunette-contracts/selection'
local panels = require '@lunette-contracts/panels'
local menu = require '@lunette-contracts/menu'
local notifications = require '@lunette-contracts/notifications'
local theme = require '@lunette-contracts/theme'
local workspaceFrame = require '@lunette-contracts/workspace-frame'
local uiHost = require '@lunette-contracts/ui-host'
local components = require '@lunette-contracts/ui-components'
local workspaces = require '@lunette-contracts/workspaces'
local gizmo = require '@lunette-plugins/manipulation/gizmo-geometry'
local uiPanels = require '@testing/ui-panels'
local vrUi = require '@testing/vr-ui'
local wristMenu = require '@testing/wrist-menu'

local physical = {}

export type Name = 'window' | 'other' | 'mirror'

export type Fixture = {
  native: testing.Native,
  log: { string },
  -- The changes of native keyboard focus since the last `settle`, such as `window in` and `window out`.
  changes: { string },
  held: { KeyCode },
  -- The panels by name, facing the head side by side: `window` ahead, `mirror` to its right, and `other` to its left.
  panels: { [string]: panels.Panel },
  window: any,
  monitor: any,
  focus: focus.Service,
  interaction: interaction.Service,
  selection: selection.Service,
  menu: menu.Service,
  notifications: notifications.Service,
  frames: workspaceFrame.Service,
  theme: theme.Service,
  -- Both controllers, which are untracked at first, and the toolkit panels that they point at.
  controls: vrUi.Fixture,
  ui: uiPanels.Recorder,
  owner: adapter.Context,
  -- The direction of the mouse cursor from the head at its latest update.
  cursor: vector?,
  -- Metres from the head to the mouse's cursor.
  depth: number?,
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

-- Records the native focus that a seat gives and takes, by the name of the sink. A window that a test opens has none.
local function watch(f: Fixture, seat: any, names: { [any]: string }): ()
  local setFocus = seat.setFocus
  function seat.setFocus(self: any, sink: any): boolean
    local before = self.focus
    if before ~= sink then
      if before then
        table.insert(f.changes, (names[before] or 'opened window') .. ' out')
      end
      if sink then
        table.insert(f.changes, (names[sink] or 'opened window') .. ' in')
      end
    end
    return setFocus(self, sink)
  end
end

-- `captured` is false for a session in which capture has not started, so no mouse or keyboard reaches it.
function physical.boot(options: { read captured: boolean?, read settings: { [string]: any }? }?): Fixture
  local native = testing.native()
  local f: Fixture = { native = native, log = {}, changes = {}, held = {}, panels = {} } :: any
  native.events.headPose:set(lovr.math.newMat4():translate(0, 1.5, 0))
  local monitor = native.newMonitor 'DP-1'
  native.events.monitors[monitor.id] = monitor
  local service: panels.Service
  f.ui = uiPanels.new(function(): Mat4
    return f.frames:current()
  end)
  f.controls = vrUi.attach(native)
  local settings: { [string]: any } = table.clone(if options and options.settings then options.settings else {})
  settings.interaction = {
    drive = function(pointer: interaction.Pointer, input: interaction.Input, offered: any, base: any): ()
      if pointer.kind == 'mouse' then
        f.cursor, f.depth = input.direction, input.depth
      end
      base(pointer, input, offered)
    end,
  }
  settings['desktop/mouse-pointer'] = settings['desktop/mouse-pointer'] or { speed = 0.002 }
  desktop.run {
    settings = settings :: any,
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
              selection.capability,
              panels.capability,
              menu.capability,
              notifications.capability,
              workspaceFrame.capability,
              theme.capability,
              uiHost.capability,
              components.capability,
              workspaces.capability,
              history.capability,
            },
            init = function(context: adapter.Context): ()
              f.owner = context
              f.focus = context:require(focus.capability)
              f.interaction = context:require(interaction.capability)
              f.selection = context:require(selection.capability)
              f.menu = context:require(menu.capability)
              f.notifications = context:require(notifications.capability)
              f.frames = context:require(workspaceFrame.capability)
              f.theme = context:require(theme.capability)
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
  watch(f, native.events.defaultSeat, { [window.sink] = 'window', [other.sink] = 'other' })
  for _, seat in native.events.seats do
    watch(f, seat, { [window.sink] = 'window', [other.sink] = 'other' })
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

function physical.modifiedClick(f: Fixture, additive: boolean?): ()
  physical.press(f, 'lgui')
  if additive then
    physical.press(f, 'lshift')
  end
  physical.click(f)
  if additive then
    physical.release(f, 'lshift')
  end
  physical.release(f, 'lgui')
  physical.step()
end

function physical.wheel(f: Fixture, detents: number): ()
  f.native.captureMouse { kind = 'wheel', dx = 0, dy = detents }
  physical.step()
end

-- The surface under the mouse cursor, or nil over nothing.
function physical.hovered(f: Fixture): any
  local under = f.interaction:under 'mouse'
  return if under then under.surface else nil
end

-- Moves the mouse towards a runtime-space point in short steps, until the cursor is as near to it as the angle in radians.
local function approach(f: Fixture, at: vector, near: number, reached: () -> boolean): boolean
  local eyes = vector.create(0, 1.5, 0)
  local wanted = vector.normalize(at - eyes)
  for _ = 1, 200 do
    local cursor = assert(f.cursor, 'the mouse has moved')
    local yaw = math.atan2(wanted.x, -wanted.z) - math.atan2(cursor.x, -cursor.z)
    local pitch = math.asin(wanted.y) - math.asin(cursor.y)
    if math.abs(yaw) + math.abs(pitch) < near and reached() then
      return true
    end
    physical.move(f, math.clamp(yaw / 0.002, -45, 45), math.clamp(-pitch / 0.002, -45, 45))
  end
  return false
end

-- Moves the mouse until the cursor rests on the content of a panel, near its middle.
function physical.point(f: Fixture, name: Name): ()
  local wanted = f.panels[name]
  local function there(): boolean
    return physical.hovered(f) == wanted
  end
  if not there() and not approach(f, physical.position(f, name), 0.2, there) then
    error('the cursor never reached ' .. name, 2)
  end
end

-- Moves the mouse until the cursor rests on a node of a toolkit panel, or on what covers the node.
function physical.over(f: Fixture, node: uiHost.Node): ()
  local x, y, z = f.ui:placed(node:pose()):getPosition()
  local function there(): boolean
    return true
  end
  if not approach(f, vector.create(x, y, z), 0.002, there) then
    error('the cursor never reached the node', 2)
  end
end

-- Moves the cursor to the right from the window's centre until it rests on something that `accepts`.
local function seek(f: Fixture, what: string, accepts: (any, any) -> boolean): ()
  -- A handle can cover the centre, so the cursor goes there whatever it then rests on.
  approach(f, physical.position(f, 'window'), 0.002, function(): boolean
    return true
  end)
  for _ = 1, 120 do
    physical.move(f, 5, 0)
    local hovered = physical.hovered(f)
    if hovered and accepts(hovered, f.interaction:pointerOf 'mouse') then
      return
    end
  end
  error('the cursor never reached ' .. what, 3)
end

-- Moves the cursor onto the right edge of the window's frame.
function physical.frameEdge(f: Fixture): ()
  seek(f, 'the right edge of the frame', function(surface: any): boolean
    return surface.kind == nil and surface.grabbable == false and surface.pose == nil
  end)
end

-- Moves the cursor from a panel's content across the gap to the grip beyond its bottom-right corner, in the steps of a slow
-- hand.
function physical.handle(f: Fixture, name: Name): ()
  local panel = f.panels[name]
  local w, h = panel.width :: number, panel.height :: number
  -- The shipped frame is one degree thick from the head, and only the grip reaches farther than that from the
  -- panel's right edge, so the cursor goes there.
  local band = math.tan(math.rad(1)) * vector.magnitude(physical.position(f, name) - vector.create(0, 1.5, 0))
  -- What hangs below the panel is its decorations' own, so the cursor searches downwards.
  for down = 1, 24 do
    local x, y, z = panel.pose:mul(w / 2 + band * 1.2, -h / 2 - down * 0.004, 0)
    approach(f, vector.create(x, y, z), 0.002, function(): boolean
      return true
    end)
    local under = f.interaction:under 'mouse'
    local pointer: any = f.interaction:pointerOf 'mouse'
    if under and under.part == 'frame' and (under.panel :: any) == panel and pointer.hitX > w + band * 1.05 then
      return
    end
  end
  error('the cursor never reached the grip of ' .. name, 2)
end

-- Moves the cursor onto a handle of the gizmo on the selected window: its kind, and the axis it acts on.
function physical.gizmo(f: Fixture, kind: string, axis: number): ()
  seek(f, `the {kind} handle of axis {axis}`, function(surface: any, pointer: any): boolean
    local handle: any = if surface.grabTarget then gizmo.HANDLES[pointer.hitX] else nil
    return handle ~= nil and handle.kind == kind and handle.axis == axis
  end)
end

-- Moves the cursor up in steps until it rests on nothing. A small step also stops on the frame around a panel.
function physical.away(f: Fixture, step: number?): ()
  for _ = 1, 400 do
    physical.move(f, 0, -(step or 45))
    if physical.hovered(f) == nil then
      return
    end
  end
  error('the cursor never left the panels', 2)
end

-- Moves the cursor up from a panel's content until it rests on the upper edge of the panel's frame.
function physical.edge(f: Fixture, name: Name): ()
  physical.point(f, name)
  for _ = 1, 400 do
    local under = f.interaction:under 'mouse'
    if under and under.part == 'frame' and (under.panel :: any) == f.panels[name] then
      return
    end
    physical.move(f, 0, -4)
  end
  error('the cursor never reached the frame of ' .. name, 2)
end

-- Clicks a panel's content to focus it, and forgets what the sinks received so far.
function physical.focus(f: Fixture, name: Name): ()
  physical.point(f, name)
  physical.click(f)
  physical.settle(f)
end

function physical.settle(f: Fixture): ()
  table.clear(f.log)
  table.clear(f.changes)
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
    local hovered: any = physical.hovered(f)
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

-- The colour of the lines that the desktop draws around a surface: `quiet`, `typed` while keys go to the surface, `lit`
-- while its frame takes them, or `none` without lines.
function physical.outline(f: Fixture, surface: any): string
  table.clear(f.native.events.draw)
  lovr.draw(f.native.events.pass :: any)
  local colors = f.theme:current().colors
  local names: { [string]: any } = { quiet = colors.muted, typed = colors.ink, lit = colors.accent }
  local wanted = vector.pack(surface.pose:getPosition())
  for _, call in f.native.events.draw :: { any } do
    if call[1] == 'capsule' and vector.magnitude(vector.pack(call.transform:getPosition()) - wanted) < 1e-4 then
      for name, color in names do
        local drawn = call.state.setColor
        if math.abs(drawn[1] - color[1]) + math.abs(drawn[2] - color[2]) + math.abs(drawn[3] - color[3]) < 1e-6 then
          return name
        end
      end
      return 'another colour'
    end
  end
  return 'none'
end

function physical.close(_f: Fixture): ()
  lovr.quit()
end

return physical
