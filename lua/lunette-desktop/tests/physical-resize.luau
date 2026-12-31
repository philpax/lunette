-- Mouse drags of a frame's edges, corners, and grip on the shipped desktop. The window's client answers a few frames late
-- and rounds every size to whole character cells, as a terminal does, and the edge or corner opposite the dragged one
-- stays where it is at every frame of the drag, after the late answer, and after undo and redo.
local testing = require '@testing'
local vocabulary = require '@lunette-contracts/vocabulary'
local curved = require '@lunette-plugins/graphics/curved-surface'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

-- A character cell in pixels, and how many frames the client takes to draw a size that it is asked for.
local ACROSS, DOWN = 9, 18
local LATE = 4
-- How far, in metres, a point that stays can be from its place.
local STILL = 1e-4
local TITLEBAR = 'desktop/decorations/window/1'

local f = physical.boot()
local panel, source = f.panels.window, f.window

-- The requests that the client has yet to draw, oldest first, with the frames until it does.
local pending: { { width: number, height: number, frames: number } } = {}
local heard = #source.requests

local function cells(size: number, cell: number): number
  return math.max(1, math.floor(size / cell)) * cell
end

-- A frame of the client: it hears new requests, and draws each one some frames after it came. The commit of the newest
-- one answers.
local function serve(): ()
  while heard < #source.requests do
    heard += 1
    local request = source.requests[heard]
    table.insert(pending, { width = request.width, height = request.height, frames = LATE })
  end
  for _, request in pending do
    request.frames -= 1
  end
  local drawn = pending[1]
  if drawn and drawn.frames <= 0 then
    table.remove(pending, 1)
    local width, height = cells(drawn.width, ACROSS), cells(drawn.height, DOWN)
    if #pending == 0 then
      source:answer(width, height)
    else
      source.width, source.height = width, height
    end
  end
end

-- The place of a point of a surface, given by its shares of the width and the height.
local function placed(surface: any, x: number, y: number): vector
  local shape = curved.surface(surface.width, surface.height, surface.curve or 0, surface.curveAxis or 0)
  local px, py, pz = curved.point(shape, x * shape.width, y * shape.height)
  return vector.pack(surface.pose:mul(px, py, pz))
end

local function apart(surface: any, x: number, y: number, place: vector): number
  return vector.magnitude(placed(surface, x, y) - place)
end

-- The elements of the panel's pose and its sizes.
local function state(): { number }
  local result = { panel.pose:unpack(true) }
  for _, value in { source.width, source.height, panel.width, panel.height, panel.curve } do
    result[#result + 1] = value
  end
  return result
end

local function same(actual: { number }, wanted: { number }, label: string): ()
  for index, value in actual do
    if index <= 18 then
      expect.equal(value, wanted[index], `{label}: value {index}`)
    else
      expect.near(value, wanted[index], 1e-12, `{label}: value {index}`)
    end
  end
end

-- Runs frames in which nothing but the client acts, and checks the still point at each.
local function rest(frames: number, x: number, y: number, place: vector, label: string): ()
  for index = 1, frames do
    serve()
    physical.step()
    local away = apart(panel, x, y, place)
    expect.truthy(away <= STILL, `{label}, frame {index}: the still point is {away} m away`)
  end
end

-- Moves the cursor onto a point beside a surface, given by its shares of the width and the height and by metres
-- outwards from there.
local function onto(surface: any, x: number, y: number, right: number, down: number): ()
  local shape = curved.surface(surface.width, surface.height, surface.curve or 0, surface.curveAxis or 0)
  local px, py, pz = curved.point(shape, x * shape.width + right, y * shape.height + down)
  local place = vector.pack(surface.pose:mul(px, py, pz))
  physical.over(
    f,
    {
      pose = function(): Mat4
        return lovr.math.newMat4():translate(place)
      end,
    } :: any
  )
  physical.step()
end

local function reset(curve: number, axis: number): ()
  pending, heard = {}, #source.requests
  source.width, source.height, source.configuring = 110 * ACROSS, 28 * DOWN, false
  panel:setCurve(curve, axis)
  panel:setSize(0.8)
  panel:setPose(lovr.math.newMat4():translate(0, 1.5, -1))
  physical.focus(f, 'window')
end

-- The session of the drag that the mouse holds.
local function dragging(): any
  local pointer: any = f.interaction:pointerOf 'mouse'
  return assert(pointer.session, 'the press starts a drag')
end

local MIDDLE = 0.5
-- Each drag: its name, where it presses as shares of the panel and metres beyond them, how far the mouse moves in a
-- frame, the point that stays, as shares of the panel, and the panel's curve and axis.
local DRAGS = {
  { 'top left', 0, 0, -0.008, -0.008, -9, -5, 1, 1, 0, 0 },
  { 'bottom right', 1, 1, 0.008, -0.01, 7, 6, 0, 0, 0, 0 },
  { 'top right', 1, 0, 0.008, -0.008, 8, -6, 0, 1, 0.5, 0 },
  { 'right', 1, 0.5, 0.008, 0, 9, -3, 0, MIDDLE, 0.5, 0 },
  { 'left', 0, 0.5, -0.008, 0, -9, 3, 1, MIDDLE, -0.5, 0.4 },
  { 'top', 0.5, 0, 0, -0.008, 4, -7, MIDDLE, 1, -0.5, 0.4 },
}

test('a window of cells that answers late keeps the point opposite the dragged one, through undo and redo', function()
  -- The notification that capture started ends, which would cover the frame.
  for _ = 1, 20 do
    physical.step(1)
  end
  for _, given in DRAGS do
    local name = given[1] :: string
    local x, y = given[8] :: number, given[9] :: number
    reset(given[10] :: number, given[11] :: number)
    onto(panel, given[2] :: number, given[3] :: number, given[4] :: number, given[5] :: number)
    local before, still = state(), placed(panel, x, y)
    physical.button(f, 1, true)
    physical.step()
    local edges = assert(dragging().edges, 'which moves edges')
    expect.equal(if edges.horizontal == 'left' then 1 elseif edges.horizontal then 0 else MIDDLE, x, name)
    expect.equal(if edges.vertical == 'top' then 1 elseif edges.vertical then 0 else MIDDLE, y, name)
    local sizes: { [string]: boolean } = {}
    for frame = 1, 20 do
      -- Outwards, and then back past the start.
      local way = if frame <= 8 then 1 else -1
      serve()
      physical.move(f, way * (given[6] :: number), way * (given[7] :: number))
      sizes[source.width .. 'x' .. source.height] = true
      local away = apart(panel, x, y, still)
      expect.truthy(away <= STILL, `{name}, frame {frame} of the drag: the still point is {away} m away`)
    end
    local count = 0
    for _ in sizes do
      count += 1
    end
    expect.truthy(count >= 6, `{name}: the client drew {count} sizes during the drag`)
    physical.button(f, 1, false)
    physical.step()
    expect.truthy(panel.resizing, name .. ': the drag ends before the client answers')
    rest(LATE + 3, x, y, still, name .. ', after the drag')
    expect.falsy(panel.resizing, name .. ': the client has answered')
    local after = state()
    expect.truthy(after[17] ~= before[17] or after[18] ~= before[18], name .. ': the window has another size')
    expect.equal(
      source:getProperty(vocabulary.POSE_PROPERTY),
      vocabulary.encodePose(panel.pose),
      name .. ': the drop remembers the pose at the answer'
    )
    physical.chord(f, 'lgui', 'z')
    rest(LATE + 3, x, y, still, name .. ', undo')
    same(state(), before, name .. ', undone')
    physical.chord(f, 'lgui', 'lshift', 'z')
    rest(LATE + 3, x, y, still, name .. ', redo')
    same(state(), after, name .. ', redone')
  end
end)

test('Escape during a drag brings back the size and the place, and the still corner never moves', function()
  reset(0.5, 0)
  onto(panel, 0, 0, -0.008, -0.008)
  local before, still = state(), placed(panel, 1, 1)
  physical.button(f, 1, true)
  physical.step()
  for _ = 1, 12 do
    serve()
    physical.move(f, -9, -6)
  end
  physical.chord(f, 'escape')
  physical.button(f, 1, false)
  rest(LATE * 4, 1, 1, still, 'cancelled')
  same(state(), before, 'at rest')
end)

-- Moves the cursor onto the grip beyond the bottom-right corner, along the bend of the panel. What hangs below the panel
-- is its decorations' own, so the cursor searches downwards.
local function ontoGrip(): ()
  local band = math.tan(math.rad(1)) * vector.magnitude(physical.position(f, 'window') - vector.create(0, 1.5, 0))
  for down = 1, 24 do
    onto(panel, 1, 1, band * 1.2, down * 0.004)
    local under, pointer: any = f.interaction:under 'mouse', f.interaction:pointerOf 'mouse'
    if under and under.class == 'handle' and (under.panel :: any) == panel and pointer.hitX > panel.width then
      return
    end
  end
  error('the cursor never reached the grip', 2)
end

local function draw(): ()
  table.clear(f.native.events.draw)
  lovr.draw(f.native.events.pass :: any)
end

test('the titlebar is drawn below the window while its size changes', function()
  reset(0, 0)
  local bar = assert(f.ui:panel(TITLEBAR), 'the window has a titlebar')
  -- The titlebar hangs from the panel again as it draws, after the client's commit.
  local function gap(): (number, number)
    draw()
    local at = lovr.math.newMat4(panel.pose):invert():mul(bar:pose())
    local x, y = at:getPosition()
    return x, y + panel.height / 2
  end
  physical.step()
  local _, below = gap()
  onto(panel, 1, 1, 0.008, -0.01)
  physical.button(f, 1, true)
  physical.step()
  for frame = 1, 15 do
    serve()
    physical.move(f, 8, 6)
    local x, y = gap()
    expect.near(x, 0, STILL, `frame {frame}: in the middle`)
    expect.near(y, below, STILL, `frame {frame}: as far below the bottom edge`)
  end
  physical.button(f, 1, false)
  rest(LATE + 3, 0, 0, placed(panel, 0, 0), 'after the drag')
  physical.chord(f, 'lgui', 'z')
  rest(LATE + 3, 0, 0, placed(panel, 0, 0), 'undo')
end)

-- Where the grip of the window's frame is drawn.
local function grip(): vector
  draw()
  local centre = physical.position(f, 'window')
  for _, call in f.native.events.draw :: { any } do
    if call[1] == 'sphere' and vector.magnitude(vector.pack(call.transform:getPosition()) - centre) < 1e-4 then
      return vector.pack(call.transform:mul(call[2], call[3], call[4]))
    end
  end
  error('the frame draws no grip', 2)
end

test('a drag of the grip scales the window about its top-left corner, with the grip under the cursor', function()
  for _, curve in { 0, 0.5, -0.5 } do
    reset(curve, 0)
    ontoGrip()
    local before, still = state(), placed(panel, 0, 0)
    local width = panel.width
    local held = grip()
    -- How far the grip lies from the cursor's ray along the way that it takes as the window scales. A uniform scale
    -- cannot follow the part of the cursor's motion across that way.
    local function ahead(way: vector): number
      local aim = assert(f.interaction:aimOf 'mouse')
      local toward = grip() - aim.origin
      return vector.dot(toward - aim.direction * vector.dot(toward, aim.direction), way)
    end
    local pressed = assert(f.interaction:aimOf 'mouse')
    physical.button(f, 1, true)
    physical.step()
    dragging()
    for frame = 1, 12 do
      physical.move(f, 8, 6)
      local away = apart(panel, 0, 0, still)
      expect.truthy(away <= STILL, `curve {curve}, frame {frame}: the corner is {away} m away`)
      local taken = grip() - held
      local way = vector.normalize(taken)
      local toward = held - pressed.origin
      local first = vector.dot(toward - pressed.direction * vector.dot(toward, pressed.direction), way)
      expect.near(ahead(way), first, 2e-3, `curve {curve}, frame {frame}: the grip stays where the cursor holds it`)
    end
    expect.truthy(vector.magnitude(grip() - held) > 0.1, 'the grip came along')
    expect.truthy(panel.width > width * 1.1, 'and the window is larger')
    physical.button(f, 1, false)
    physical.step()
    local after = state()
    physical.chord(f, 'lgui', 'z')
    same(state(), before, 'undone')
    physical.chord(f, 'lgui', 'lshift', 'z')
    same(state(), after, 'redone')
    physical.chord(f, 'lgui', 'z')
  end
end)

test('a drag of a corner of a toolkit panel keeps the opposite corner, at once and past its least size', function()
  physical.focus(f, 'window')
  physical.away(f)
  physical.click(f, 2)
  physical.run(f, 6)
  local list: any = assert(f.ui:panel 'desktop/menu/list', 'the secondary click opens the list'):surface()
  expect.falsy(list.hidden, 'the list shows')
  onto(list, 0.5, 0.5, 0, 0)
  onto(list, 0, 0, -0.004, -0.004)
  local before = { list.pose:unpack(true) }
  local width, still = list.width, placed(list, 1, 1)
  physical.button(f, 1, true)
  physical.step()
  dragging()
  local least = math.huge
  for frame = 1, 40 do
    local way = if frame <= 8 then -1 else 1
    physical.move(f, way * 14, way * 12)
    least = math.min(least, list.contentWidth)
    local away = apart(list, 1, 1, still)
    expect.truthy(away <= STILL, `frame {frame}: the still corner is {away} m away`)
  end
  expect.near(least, 0.05, 1e-9, 'the drag reaches the least width')
  physical.chord(f, 'escape')
  physical.button(f, 1, false)
  physical.step()
  expect.near(list.width, width, 1e-9, 'Escape brings back the size')
  for index, element in { list.pose:unpack(true) } do
    expect.equal(element, before[index], 'and the place')
  end
end)

test('undo and redo give a resized toolkit panel its exact size and place', function()
  -- The history holds the changes of panels that are remembered by name, as the bindings panel is.
  -- It shows from the start, until its chord hides it.
  physical.focus(f, 'window')
  local bindings: any = assert(assert(f.ui:panel 'desktop/bindings', 'the bindings panel exists'):surface())
  expect.falsy(bindings.hidden, 'the bindings panel shows')
  local function sizes(): { number }
    local result = { bindings.pose:unpack(true) }
    for _, value in { bindings.width, bindings.height, bindings.contentWidth, bindings.contentHeight } do
      result[#result + 1] = value
    end
    return result
  end
  local function at(wanted: { number }, label: string): ()
    for index, value in sizes() do
      expect.equal(value, wanted[index], `{label}: value {index}`)
    end
  end
  onto(bindings, 0.5, 0.5, 0, 0)
  onto(bindings, 0, 0, -0.004, -0.004)
  local before, still = sizes(), placed(bindings, 1, 1)
  physical.button(f, 1, true)
  physical.step()
  dragging()
  for _ = 1, 6 do
    physical.move(f, 10, 9)
  end
  physical.button(f, 1, false)
  physical.step()
  local after = sizes()
  expect.truthy(after[17] < before[17] * 0.98, 'the panel is narrower')
  expect.truthy(apart(bindings, 1, 1, still) <= STILL, 'from the corner that stays')
  physical.chord(f, 'lgui', 'z')
  at(before, 'undo')
  physical.chord(f, 'lgui', 'lshift', 'z')
  at(after, 'redo')
end)

return test
