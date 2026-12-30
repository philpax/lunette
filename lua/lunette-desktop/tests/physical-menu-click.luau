-- A secondary click on empty space brings the wrist menu's list to the mouse cursor, on the shipped desktop with
-- neither wrist tracked.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local versionedFile = require '@lunette-plugins/storage/versioned-file'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local ROW = 'actions/' .. uiHost.keyOf 'desktop/launcher'
local HEAD = vector.create(0, 1.5, 0)
local f = physical.boot()

local function list(): any
  return assert(f.ui:panel 'desktop/menu/list', 'the list exists')
end

local function shown(): boolean
  return not list():surface().hidden
end

local function scale(): number
  return list():surface().width / list():size()
end

-- The direction from the head to the list's top-left corner, and the distance.
local function corner(): (vector, number)
  local surface = list():surface()
  local x, y, z = list():pose():mul(-surface.width / 2, surface.height / 2, 0)
  local toward = vector.create(x, y, z) - HEAD
  return vector.normalize(toward), vector.magnitude(toward)
end

-- Moves the cursor to an angle right of ahead and an angle above level, in radians.
local function turnTo(yaw: number, pitch: number): ()
  for _ = 1, 100 do
    local cursor = assert(f.cursor, 'the mouse has moved')
    local right = yaw - math.atan2(cursor.x, -cursor.z)
    local up = pitch - math.asin(cursor.y)
    if math.abs(right) + math.abs(up) < 0.01 then
      return
    end
    physical.move(f, math.clamp(right / 0.002, -45, 45), math.clamp(-up / 0.002, -45, 45))
  end
  error('the cursor never reached the angle', 2)
end

-- Two places above the panels, far enough apart that a list opened at one leaves the other empty.
local function leftSpace(): ()
  turnTo(-0.5, 0.6)
  expect.equal(physical.hovered(f), nil, 'the cursor is on nothing')
end

local function rightSpace(): ()
  turnTo(0.4, 0.6)
  expect.equal(physical.hovered(f), nil, 'the cursor is on nothing')
end

local function expectAtCursor(): ()
  for _ = 1, 4 do
    physical.step()
    -- Whenever it shows, it has the size that it was placed with.
    expect.truthy(not shown() or math.abs(list():size() - 0.48) < 1e-3, 'it never shows in another size')
  end
  expect.truthy(shown(), 'the list shows')
  local direction = corner()
  expect.truthy(vector.angle(direction, assert(f.cursor)) < 0.01, 'its top-left corner is at the cursor')
  expect.near(scale(), 1.25, 1e-3, 'it has the same physical size wherever it opens')
  local nx, ny, nz = list():pose():mul(0, 0, 1, 0)
  local toHead = HEAD - vector.create(list():pose():getPosition())
  expect.truthy(vector.angle(vector.create(nx, ny, nz), toHead) < 0.01, 'it faces the head')
  local _, rise = list():pose():mul(1, 0, 0, 0)
  expect.truthy(math.abs(rise) < 1e-6, 'it is upright')
end

test('a secondary click on a window or a mirror reaches it and opens nothing', function()
  for _, name: physical.Name in { 'window', 'mirror' } do
    physical.point(f, name)
    physical.settle(f)
    physical.click(f, 2)
    physical.step()
    expect.truthy(string.find(physical.received(f), name .. ' +right button', 1, true), name .. ' is clicked')
    expect.falsy(shown(), 'no list opens over ' .. name)
  end
end)

test('a secondary drag over empty space opens nothing', function()
  leftSpace()
  physical.button(f, 2, true)
  physical.step()
  physical.move(f, 100, 0)
  physical.move(f, -100, 0)
  physical.button(f, 2, false)
  physical.step()
  physical.step()
  expect.falsy(shown(), 'a drag is no click')
end)

test('a hand that slips during the click still opens the list', function()
  leftSpace()
  physical.button(f, 2, true)
  physical.step()
  -- Away from the list, which opens right and down from where the button went down.
  physical.move(f, -30, -10)
  physical.button(f, 2, false)
  physical.run(f, 5)
  expect.truthy(shown(), 'the list')
  physical.click(f)
  expect.falsy(shown(), 'which a click on empty space closes')
end)

test('a secondary click on empty space opens the list at the cursor, and another moves it', function()
  leftSpace()
  physical.click(f, 2)
  expectAtCursor()
  local first = corner()
  rightSpace()
  physical.click(f, 2)
  expectAtCursor()
  expect.truthy(vector.angle(first, (corner())) > 0.05, 'it moved')
end)

test('a primary click on empty space closes it and gives it back its size', function()
  leftSpace()
  physical.click(f)
  physical.step()
  expect.falsy(shown(), 'the list closes')
  expect.truthy(math.abs(scale() - 1) < 1e-6, 'at its ordinary size')
end)

test('a list opens as far away as the last one that the cursor was on, until the wheel moves the cursor', function()
  local function opened(): number
    leftSpace()
    physical.click(f, 2)
    physical.run(f, 6)
    local _, distance = corner()
    return distance
  end
  -- Moves the cursor over the list and off it, and closes it with a click elsewhere.
  local function cross(): ()
    turnTo(-0.35, 0.45)
    expect.equal(physical.hovered(f), list():surface(), 'the cursor is on the list')
    rightSpace()
    physical.click(f)
    physical.step()
    expect.falsy(shown(), 'the list closes')
  end
  local first = opened()
  for index = 1, 3 do
    cross()
    expect.near(opened(), first, 1e-3, `time {index}`)
  end
  cross()
  physical.wheel(f, 3)
  physical.step()
  local depth = assert(f.depth, 'the mouse has moved')
  expect.near(opened(), depth * 0.9, 1e-3, 'before the depth that the wheel gave the cursor')
  cross()
end)

test('a resized list fills its panel, and has its own size again once it closes', function()
  leftSpace()
  physical.click(f, 2)
  physical.run(f, 6)
  local surface = list():surface()
  surface:setContentSize(0.9, 0.5)
  physical.run(f, 2)
  local width, height = list():size()
  expect.near(width, 0.9, 1e-6, 'the panel is wider')
  expect.near(height, 0.5, 1e-6, 'and shorter')
  local row = assert(f.ui:node('desktop/menu/list', ROW), 'the list has the row'):panelBounds()
  expect.truthy(row.width > 0.85, 'its rows are as wide as the panel')
  local band = assert(f.ui:node('desktop/menu/list', 'header/band'), 'the list has a header'):panelBounds()
  expect.near(band.y + band.height, 0.5, 1e-6, 'and its header is along the bottom edge')
  rightSpace()
  physical.click(f)
  physical.step()
  expect.falsy(shown(), 'the list closes')
end)

test('once grabbed and moved, the list stays through a click elsewhere', function()
  leftSpace()
  physical.click(f, 2)
  turnTo(-0.35, 0.45)
  expect.equal(physical.hovered(f), list():surface(), 'the cursor is on the list')
  physical.press(f, 'lgui')
  physical.button(f, 1, true)
  physical.step()
  physical.move(f, -40, -40)
  physical.button(f, 1, false)
  physical.step()
  physical.release(f, 'lgui')
  physical.step()
  rightSpace()
  physical.click(f)
  physical.step()
  expect.truthy(shown(), 'it stays until it is closed')
end)

test('a list that a click brought out is not saved, even once moved, so a reload leaves it closed', function()
  physical.run(f, 60)
  local file = f.native.events.files['settings.saved']
  if file then
    local loaded = versionedFile.parse(file, 'settings.saved', 1)
    assert(loaded.kind == 'data', 'the file parses')
    local entries = loaded.data.entries
    expect.equal(entries['desktop/menu'], nil, 'it is not saved as open')
    local memory = entries['desktop/placement-memory']
    expect.falsy(memory and memory.placements and memory.placements.entries['desktop/menu'], 'nor is its place')
  end
end)

test('another secondary click brings a moved list back to the cursor, where a click elsewhere closes it', function()
  rightSpace()
  physical.click(f, 2)
  expectAtCursor()
  leftSpace()
  physical.click(f)
  physical.step()
  expect.falsy(shown(), 'the list closes')
end)

return test
