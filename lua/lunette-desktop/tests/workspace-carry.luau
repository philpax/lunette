-- Covers a switch of workspace while a grab holds panels, and what Select all takes, in the shipped desktop with a
-- captured mouse and keyboard.
local testing = require '@testing'
local history = require '@lunette-contracts/history'
local interaction = require '@lunette-contracts/interaction'
local panels = require '@lunette-contracts/panels'
local vocabulary = require '@lunette-contracts/vocabulary'
local workspaces = require '@lunette-contracts/workspaces'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot { settings = { ['desktop/workspaces'] = { names = { 'one', 'two' } } } }
local ws = f.owner:require(workspaces.capability)
local timeline = f.owner:require(history.capability)
local window, other, mirror = f.panels.window, f.panels.other, f.panels.mirror

local function named(name: string): workspaces.Id
  for _, workspace in ws:list() do
    if workspace.name == name then
      return workspace.id
    end
  end
  error('missing workspace ' .. name)
end
local one, two = named 'one', named 'two'

local HOME: { [panels.Panel]: Mat4 } = {}
for _, panel in { window, other, mirror } do
  HOME[panel] = lovr.math.newMat4(panel.pose)
end

-- Puts every panel back in the first workspace, where the desktop placed it.
local function reset(): ()
  ws:activate(one)
  for panel, pose in HOME do
    if ws:isPinned(panel) then
      ws:unpin(panel)
    end
    ws:assign(panel, one)
    panel:setPose(pose)
  end
  f.selection:clear()
  physical.step()
  physical.received(f)
end

local function placed(panel: panels.Panel, pose: Mat4): boolean
  return vocabulary.encodePose(panel.pose) == vocabulary.encodePose(pose)
end

local function belongs(panel: panels.Panel, id: workspaces.Id): boolean
  return ws:memberships(panel)[id] == true
end

-- The cursor comes from empty space, so it stops at the panel's near side, clear of a gizmo at the centre of a group.
local function hold(name: any): ()
  physical.away(f)
  physical.point(f, name)
  physical.press(f, 'lgui')
  physical.button(f, 1, true)
  physical.step()
  physical.move(f, 60, 0)
  expect.truthy(f.interaction:pointerOf('mouse' :: any).session, 'the drag holds the panel')
end

local function letGo(): ()
  physical.button(f, 1, false)
  physical.step()
  physical.release(f, 'lgui')
  physical.step()
end

test('a digit switches with the held panel, and one undo restores its pose and its workspace', function(): ()
  reset()
  local entries = #timeline:view().entries
  hold 'window'
  physical.chord(f, '2')
  expect.equal(ws:active().id, two, 'the digit reaches the switcher')
  expect.truthy(belongs(window, two) and not window.hidden, 'the held panel comes along')
  expect.truthy(other.hidden, 'and the others stay behind')
  expect.truthy(f.interaction:pointerOf('mouse' :: any).session, 'the grab goes on')
  physical.move(f, 40, 0)
  letGo()
  expect.equal(#timeline:view().entries, entries + 1, 'the grab and the switch make one entry')
  local after = lovr.math.newMat4(window.pose)
  expect.equal(timeline:undo().kind, 'applied', 'the undo applies')
  expect.truthy(placed(window, HOME[window]) and belongs(window, one), 'the pose and the workspace return')
  expect.equal(timeline:redo().kind, 'refused', 'a redo waits until the panel shows')
  ws:activate(one)
  expect.equal(timeline:redo().kind, 'applied', 'the redo applies there')
  expect.truthy(placed(window, after) and belongs(window, two), 'and carries the panel again')
end)

test('Escape after a carry returns the panel and leaves the user in the new workspace', function(): ()
  reset()
  local entries = #timeline:view().entries
  hold 'window'
  physical.chord(f, '2')
  physical.chord(f, 'escape')
  expect.equal(ws:active().id, two, 'the user stays')
  expect.truthy(placed(window, HOME[window]) and belongs(window, one) and window.hidden, 'the panel returns')
  letGo()
  expect.equal(#timeline:view().entries, entries, 'a cancelled carry records nothing')
end)

test('a held selection comes along whole, with the page keys that nudge depth outside a grab', function(): ()
  reset()
  assert(f.selection:replace {
    assert(f.interaction:targetFor(window)),
    assert(f.interaction:targetFor(mirror)),
  })
  hold 'window'
  physical.step()
  local before = lovr.math.newMat4(window.pose)
  physical.chord(f, 'pagedown')
  expect.equal(ws:active().id, two, 'the page key switches during the grab')
  expect.truthy(placed(window, before), 'the switch does not move what is held')
  expect.truthy(belongs(window, two) and belongs(mirror, two) and belongs(other, one), 'the members move together')
  letGo()
  expect.equal(timeline:undo().kind, 'applied', 'one undo')
  expect.truthy(belongs(window, one) and belongs(mirror, one), 'returns both')
end)

test('a mirror held by its titlebar comes along, though it gives the keys to the host desktop', function(): ()
  reset()
  physical.away(f)
  physical.point(f, 'mirror')
  physical.titlebar(f, 'mirror')
  physical.button(f, 1, true)
  physical.step()
  physical.move(f, 60, 0)
  expect.truthy(f.interaction:pointerOf('mouse' :: any).session, 'the titlebar holds the mirror')
  physical.press(f, 'lgui')
  physical.chord(f, '2')
  expect.equal(ws:active().id, two, 'the grab has the keys while it lasts')
  expect.truthy(belongs(mirror, two), 'the mirror comes along')
  letGo()
end)

test('a grab without a switch announces no change of workspace', function(): ()
  reset()
  local changes = 0
  local listening = ws:onChanged(f.owner, {
    run = function(): ()
      changes += 1
    end,
  })
  hold 'window'
  letGo()
  hold 'window'
  physical.chord(f, 'escape')
  letGo()
  listening:dispose()
  expect.equal(changes, 0, 'neither a commit nor a cancellation does')
end)

test('a grab consumes every other key, and its wheel stays depth', function(): ()
  reset()
  hold 'window'
  local depth = select(3, window.pose:getPosition())
  physical.chord(f, 'b')
  physical.chord(f, 'n')
  physical.wheel(f, 2)
  expect.equal(physical.received(f), '', 'no key reaches an application')
  expect.equal(ws:active().id, one, 'the wheel does not switch')
  expect.truthy(select(3, window.pose:getPosition()) ~= depth, 'it moves the panel in depth')
  letGo()
end)

test('a keyboard transform keeps the digits that it types', function(): ()
  reset()
  physical.point(f, 'window')
  physical.press(f, 'lgui')
  physical.chord(f, 'g')
  physical.chord(f, '2')
  physical.release(f, 'lgui')
  expect.equal(ws:active().id, one, 'a digit is a value there')
  physical.chord(f, 'escape')
end)

test('panels held by both controllers come along, however the switch is made', function(): ()
  reset()
  local held: { interaction.Pointer } = {}
  local function drive(pointer: interaction.Pointer, panel: panels.Panel, grip: boolean): ()
    local eyes = vector.create(0, 1.5, 0)
    local x, y, z = panel.pose:getPosition()
    local towards = vector.normalize(vector.create(x, y, z) - eyes)
    pointer:update({
      origin = eyes,
      direction = towards,
      pose = lovr.math.newMat4():translate(eyes):rotate(math.atan2(-towards.x, -towards.z), 0, 1, 0),
      buttons = {},
      grip = grip,
      dt = 0.016,
    }, { panel } :: any)
  end
  for _, panel in { window, other } do
    local pointer = f.interaction:newPointer(f.owner, { kind = 'controller' })
    drive(pointer, panel, true)
    expect.truthy(pointer.session, 'the grip holds the panel')
    table.insert(held, pointer)
  end
  expect.truthy(ws:activate(two), 'the wrist menu switches')
  expect.truthy(belongs(window, two) and belongs(other, two) and belongs(mirror, one), 'both held panels come along')
  for index, panel in { window, other } do
    expect.truthy(held[index].session, 'and stay held')
    drive(held[index], panel, false)
    held[index]:destroy()
  end
end)

test('a pinned panel stays pinned, and one that is sent away meanwhile stays where it was sent', function(): ()
  reset()
  ws:pin(window)
  hold 'window'
  physical.chord(f, '2')
  letGo()
  expect.truthy(ws:isPinned(window), 'a carry leaves a pin alone')
  reset()
  hold 'window'
  ws:assign(window, two)
  physical.step()
  letGo()
  expect.truthy(belongs(window, two), 'the end of the grab does not bring it back')
end)

test('the unnamed workspace that a carry empties lasts until the grab ends', function(): ()
  reset()
  local blank = ws:create().id
  ws:assign(window, blank)
  physical.step()
  local function exists(): boolean
    for _, workspace in ws:list() do
      if workspace.id == blank then
        return true
      end
    end
    return false
  end
  hold 'window'
  physical.chord(f, '1')
  expect.truthy(exists(), 'a cancellation can still return the panel')
  physical.chord(f, 'escape')
  expect.truthy(belongs(window, blank), 'and does')
  letGo()
  ws:activate(blank)
  physical.step()
  hold 'window'
  physical.chord(f, '1')
  letGo()
  expect.falsy(exists(), 'a commit lets it go')
  expect.equal(timeline:undo().kind, 'applied', 'an undo')
  expect.truthy(exists() and belongs(window, blank), 'brings it back with its panel')
end)

test('everything is the active workspace without its pinned panels', function(): ()
  reset()
  ws:assign(other, two)
  ws:pin(mirror)
  f.selection:selectAll()
  local function selected(panel: panels.Panel): boolean
    return f.selection:selected(assert(f.interaction:targetFor(panel)))
  end
  expect.truthy(selected(window), 'a panel that belongs only here is selected')
  expect.falsy(selected(mirror) or selected(other), 'a pinned one and one from another workspace are not')
  expect.truthy(f.selection:add(assert(f.interaction:targetFor(mirror))), 'a pinned panel can be added by hand')
  ws:activate(two)
  physical.step()
  f.selection:selectAll()
  expect.truthy(selected(other) and not selected(window), 'another workspace has its own')
end)

test(
  'Select panels mode lasts through a switch, and a member that leaves its group leaves the undo to it',
  function(): ()
    reset()
    f.selection:setMode(true)
    physical.press(f, 'lgui')
    physical.chord(f, '2')
    physical.chord(f, '1')
    physical.release(f, 'lgui')
    expect.truthy(f.selection:mode() and ws:active().id == one, 'the shortcuts work in the mode')
    f.selection:setMode(false)
    assert(f.selection:replace {
      assert(f.interaction:targetFor(window)),
      assert(f.interaction:targetFor(other)),
    })
    hold 'window'
    letGo()
    ws:assign(other, two)
    physical.step()
    expect.equal(#f.selection:targets(), 1, 'a member that is sent away leaves the selection')
    expect.equal(timeline:undo().kind, 'applied', 'the send is undone first')
    ws:activate(two)
    local outcome = timeline:undo()
    expect.equal(outcome.kind, 'refused', 'the move waits for its panels')
    expect.truthy(string.find((outcome :: any).reason, "'one'", 1, true), 'and names their workspace')
    physical.close(f)
  end
)

return test
