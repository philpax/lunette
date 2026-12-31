-- Keyboard focus of windows that open on the shipped desktop, and the binding that opens a terminal.
local testing = require '@testing'
local focus = require '@lunette-contracts/focus'
local panels = require '@lunette-contracts/panels'
local vocabulary = require '@lunette-contracts/vocabulary'
local workspaces = require '@lunette-contracts/workspaces'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()
local keys: focus.Service = (f.owner :: any):require(focus.capability)
local registry: panels.Service = (f.owner :: any):require(panels.capability)
local ws: workspaces.Service = (f.owner :: any):require(workspaces.capability)
local nextWindow, nextProcess = 100, 1000

local function process(): testing.Process
  nextProcess += 1
  return f.native.newProcess(nextProcess)
end

-- Opens a window out of the cursor's way, unless `anywhere` leaves its place to the desktop.
local function open(appId: string, from: testing.Process, anywhere: boolean?): testing.Window
  nextWindow += 1
  local window = f.native.newWindow(nextWindow, appId, from)
  if not anywhere then
    local pose = lovr.math.newMat4():translate(nextWindow - 100, 5, -3)
    window:setProperty(vocabulary.POSE_PROPERTY, vocabulary.encodePose(pose))
  end
  table.insert(f.native.events.windows, window)
  f.native.emit('onWindowOpened', { window = window })
  physical.run(f, 3)
  return window
end

local function close(window: testing.Window): ()
  window.dead, window.sink.dead = true, true
  table.remove(f.native.events.windows, assert(table.find(f.native.events.windows, window)))
  f.native.emit('onWindowClosed', { window = window })
  physical.run(f, 2)
end

local function panelOf(window: testing.Window): panels.Panel
  -- The parentheses drop the message, which `assert` returns as well.
  return (assert(registry:forSource(window :: any), 'the window has a panel'))
end

local function has(window: testing.Window): boolean
  return keys:focusedSink() == window.sink
end

-- Lets the start of every application so far end.
local function rest(): ()
  physical.step(31)
  physical.step(31)
end

test('an application that opens takes the keys, and a nudge of the mouse does not take them back', function()
  physical.point(f, 'window')
  physical.settle(f)
  local editor = open('editor', process())
  expect.truthy(has(editor), 'the new window has the keys')
  physical.move(f, 2, 0)
  expect.equal(physical.hovered(f), f.panels.window, 'the cursor is still where it was')
  expect.truthy(has(editor), 'and leaves the keys alone')
  physical.point(f, 'other')
  physical.point(f, 'window')
  expect.truthy(has(f.window :: any), 'going elsewhere and back takes them')
  close(editor)
  rest()
end)

test('a click on the panel under the cursor takes the keys back at once', function()
  physical.point(f, 'window')
  local editor = open('editor', process())
  expect.truthy(has(editor), 'the new window has the keys')
  physical.click(f)
  expect.truthy(has(f.window :: any), 'the clicked window has them')
  close(editor)
  rest()
end)

test('an application that opens many windows gives the keys to the first, and passes them on as it closes', function()
  local browser = process()
  local first = open('browser', browser)
  local second, third = open('browser', browser), open('browser', browser)
  expect.truthy(has(first), 'the first window keeps them')
  close(first)
  expect.truthy(has(third), 'the newest of the others has them once it closes, as after a splash screen')
  local other = assert(ws:assignToNew { panelOf(third) })
  physical.run(f, 3)
  expect.truthy(has(second), 'and one that still shows once that goes to another workspace')
  expect.truthy(other, 'which exists')
  rest()
  local later = open('browser', browser)
  expect.truthy(has(later), 'a window that the application opens later takes them')
  for _, window in { second, third, later } do
    close(window)
  end
  rest()
end)

test('a stroke, an open menu, and another workspace keep the keys where they are', function()
  physical.point(f, 'window')
  physical.click(f)
  physical.press(f, 'a')
  local editor = open('editor', process())
  expect.truthy(has(f.window :: any), 'a held key keeps them')
  physical.release(f, 'a')
  physical.run(f, 2)
  expect.truthy(has(editor), 'until its release')
  close(editor)

  physical.chord(f, 'lgui', 'd')
  physical.run(f, 6)
  local typed = keys:focused()
  expect.truthy(typed and keys:focusedSink() == nil, 'the launcher has them')
  local late = open('viewer', process())
  expect.equal(keys:focused(), typed, 'and keeps them')
  physical.chord(f, 'escape')
  physical.run(f, 6)
  close(late)
  rest()
end)

test('a source reload gives the keys to no window', function()
  physical.point(f, 'window')
  physical.click(f)
  local editor = open('editor', process())
  physical.point(f, 'other')
  local holder = keys:focusedSink()
  physical.run(f, 5)
  expect.equal(keys:focusedSink(), holder, 'windows that are open already take nothing')
  close(editor)
  rest()
end)

test('Super+Enter opens the configured terminal at the cursor, and its window has the keys', function()
  local events = f.native.events
  events.hostFiles['/data/applications/abc.desktop'] =
    '[Desktop Entry]\nType=Application\nName=Abc\nExec=abc\nCategories=System;TerminalEmulator;\n'
  f.native.emit(
    'onProcessOutput',
    { process = events.spawned[1], stream = 'stdout', text = '/home/u\n\n/data\n\n\n\n\n' }
  )
  for _ = 1, 20 do
    physical.step()
  end
  physical.away(f)
  local eyes = vector.create(0, 1.5, 0)
  local at = eyes + assert(f.cursor) * assert(f.depth)
  local before = #events.spawned
  physical.chord(f, 'lgui', 'return')
  physical.run(f, 2)
  expect.equal(#events.spawned, before + 1, 'one program starts')
  local started = events.spawned[before + 1] :: any
  expect.equal(table.concat(started.argv, ' '), 'abc', 'the listed terminal, without a command')
  local window = open('abc', started, true)
  expect.truthy(has(window), 'it has the keys')
  local pose = panelOf(window).pose
  local centre = vector.create(pose:getPosition())
  expect.near(vector.angle(centre - eyes, at - eyes), 0, 1e-3, 'its centre is at the cursor')
  expect.near(vector.magnitude(centre - eyes) / vector.magnitude(at - eyes), 0.9, 1e-3, 'a little before its depth')
  local fx, fy, fz = pose:mul(0, 0, 1, 0)
  expect.near(vector.angle(vector.create(fx, fy, fz), eyes - centre), 0, 1e-3, 'and it faces the head')
  close(window)
  physical.close(f)
end)

return test
