-- A user who drags with the mouse still breathes, leans, and turns the head, which carries the eyes some centimetres. No
-- manipulation that the mouse drives takes that for motion: the target follows the mouse alone.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()

local EYES = vector.create(0, 1.5, 0)
-- Where the head goes, in metres from where it began, with a turn as a glance to the side gives it.
local SWAY = {
  vector.create(0.03, 0, 0),
  vector.create(-0.02, 0.04, 0.03),
  vector.create(0.05, -0.03, -0.06),
}

local function look(from: vector, turn: number): ()
  f.native.events.headPose:set(lovr.math.newMat4():translate(from):rotate(turn, 0, 1, 0))
end

local function pose(): { number }
  return { f.panels.window.pose:unpack(true) }
end

local function apart(a: { number }, b: { number }): number
  local largest = 0
  for index, value in a do
    largest = math.max(largest, math.abs(value - b[index]))
  end
  return largest
end

-- Runs one manipulation with the head still, and again with the head swaying between the mouse's movements, and expects
-- the same result. `begin` starts it. Escape returns the panel, and `finish` then lets go of what `begin` holds.
local function steady(what: string, begin: () -> (), finish: () -> ()): ()
  local home = f.panels.window
  local start, width = pose(), home.width
  local results: { { number } } = {}
  for _, sways in { false, true } do
    look(EYES, 0)
    physical.focus(f, 'window')
    -- Both runs start with the cursor straight ahead, on the window's centre.
    physical.chord(f, 'lgui', 'home')
    physical.settle(f)
    begin()
    physical.step()
    -- Both runs take the same frames, and the head moves only in the second.
    local function sway(index: number): ()
      local before = pose()
      if sways then
        look(EYES + SWAY[index], 0.1 * index)
      end
      for _ = 1, 2 do
        physical.step()
        expect.near(apart(pose(), before), 0, 1e-5, `{what}: the head moves the panel, sway {index}`)
      end
    end
    -- The head moves from the first frame on, before the mouse does.
    sway(1)
    physical.move(f, 30, -12)
    sway(2)
    sway(3)
    physical.move(f, 25, 10)
    local result = pose()
    result[#result + 1] = home.width
    results[#results + 1] = result
    physical.chord(f, 'escape')
    finish()
    look(EYES, 0)
    physical.step()
    expect.near(apart(pose(), start), 0, 1e-5, what .. ' is undone')
  end
  expect.truthy(apart(start, results[1]) > 1e-3 or results[1][17] ~= width, what .. ' does something')
  expect.near(apart(results[1], results[2]), 0, 1e-4, what .. ' ends where it does with a still head')
end

local function hold(button: number, ...: KeyCode): (() -> (), () -> ())
  local keys = { ... }
  return function(): ()
    physical.press(f, table.unpack(keys))
    physical.button(f, button, true)
  end, function(): ()
    physical.button(f, button, false)
    physical.release(f, table.unpack(keys))
  end
end

test('a drag of the panel and a rotate drag', function()
  local press, release = hold(1, 'lgui')
  steady('Super+drag', function(): ()
    press()
    physical.step()
    physical.move(f, 10, 0)
  end, release)
  steady('Super+right drag', hold(2, 'lgui'))
end)

test('a drag of the titlebar', function()
  steady('the titlebar drag', function(): ()
    physical.titlebar(f, 'window')
    physical.settle(f)
    physical.button(f, 1, true)
  end, function(): ()
    physical.button(f, 1, false)
  end)
end)

test('the drags of the gizmo', function()
  for _, handle in { { 'move', 1 }, { 'turn', 2 } } do
    steady(`the {handle[1]} handle of axis {handle[2]}`, function(): ()
      physical.modifiedClick(f)
      physical.gizmo(f, handle[1] :: string, handle[2] :: number)
      physical.settle(f)
      physical.button(f, 1, true)
    end, function(): ()
      physical.button(f, 1, false)
      physical.step()
      physical.chord(f, 'lgui', 'lshift', 'a')
    end)
  end
end)

test('a drag of the frame asks the client for the same size', function()
  physical.focus(f, 'window')
  physical.frameEdge(f)
  physical.settle(f)
  physical.button(f, 1, true)
  physical.step()
  physical.move(f, 40, 0)
  local asked = #f.window.requests
  local last = f.window.requests[asked]
  for index, offset in SWAY do
    look(EYES + offset, 0.1 * index)
    physical.step()
    physical.step()
  end
  local after = f.window.requests[#f.window.requests]
  expect.equal(after.width, last.width, 'the width stays')
  expect.equal(after.height, last.height, 'and the height')
  physical.chord(f, 'escape')
  physical.button(f, 1, false)
  look(EYES, 0)
  physical.step()
end)

test('the keyboard manipulations, free and along each axis', function()
  for _, case in { 'g', 'g x', 'g y', 'g z', 'r', 'r y', 's' } do
    steady('Super+' .. case, function(): ()
      local keys = string.split(case, ' ')
      physical.chord(f, 'lgui', keys[1] :: any)
      if keys[2] then
        physical.chord(f, keys[2] :: any)
      end
    end, function(): () end)
  end
end)

return test
