-- The launcher's own panel on the shipped desktop: Super+D opens it at the mouse cursor, typing searches it, and a choice
-- or a press elsewhere closes it.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local PANEL = 'desktop/launcher'
local HEAD = vector.create(0, 1.5, 0)

local f = physical.boot()

for id, name in { editor = 'Writer', player = 'Media Player' } do
  f.native.events.hostFiles[`/data/applications/{id}.desktop`] =
    `[Desktop Entry]\nType=Application\nName={name}\nExec={id}\nCategories=Utility;\n`
end
f.native.emit(
  'onProcessOutput',
  { process = f.native.events.spawned[1], stream = 'stdout', text = '/home/u\n\n/data\n\n\n\n\n' }
)
physical.run(f, 20)

local function shown(): uiHost.Panel?
  local panel = f.ui:panel(PANEL)
  return if panel and not panel.dead then panel else nil
end

local function toggle(): ()
  physical.chord(f, 'lgui', 'd')
end

local function value(): string?
  local field = f.ui:node(PANEL, 'filter')
  return if field then field.props.value else nil
end

-- The direction from the head to the panel's top-left corner, and the distance.
local function corner(): (vector, number)
  local panel = assert(shown(), 'the launcher is open')
  local surface = assert(panel:surface())
  local x, y, z = f.ui:placed(panel:pose()):mul(-(surface.width :: number) / 2, (surface.height :: number) / 2, 0)
  local toward = vector.create(x, y, z) - HEAD
  return vector.normalize(toward), vector.magnitude(toward)
end

test('it opens at the cursor with the keys, starts what was typed, and gives the keys back', function()
  physical.focus(f, 'window')
  physical.received(f)
  local cursor = assert(f.cursor)
  local depth = assert(f.depth)
  toggle()
  -- No time passes between the chord and the typing.
  physical.type(f, 'wri')
  physical.run(f, 4)
  local direction, distance = corner()
  expect.truthy(vector.angle(direction, cursor) < 0.01, 'its corner is at the cursor')
  expect.near(distance, depth * 0.9, 0.02, 'a little before the window')
  expect.equal(value(), 'wri', 'nothing that was typed is lost')
  expect.falsy(f.ui:pressable 'desktop/keyboard', 'the virtual keyboard stays away')
  expect.equal(physical.received(f), '', 'and the window receives none of it')
  local started = #f.native.events.spawned
  physical.chord(f, 'return')
  physical.run(f, 4)
  expect.equal(#f.native.events.spawned, started + 1, 'Enter starts one application')
  expect.equal(table.concat((f.native.events.spawned[started + 1] :: any).argv, ' '), 'editor')
  expect.equal(shown(), nil, 'and closes the launcher')
  physical.type(f, 'a')
  expect.equal(physical.received(f), 'window +a, window -a', 'the window has the keys again')
end)

test('the binding, Escape, and a press elsewhere each close it, and it opens empty', function()
  physical.focus(f, 'window')
  toggle()
  physical.type(f, 'media')
  physical.run(f, 4)
  toggle()
  physical.run(f, 2)
  expect.equal(shown(), nil, 'the binding closes it')
  toggle()
  physical.run(f, 4)
  expect.equal(value(), '', 'and what was typed is gone')
  physical.chord(f, 'escape')
  physical.run(f, 2)
  expect.equal(shown(), nil, 'Escape closes it')
  toggle()
  physical.run(f, 4)
  physical.point(f, 'other')
  physical.received(f)
  expect.truthy(shown(), 'the cursor leaves it open')
  physical.click(f)
  physical.run(f, 2)
  expect.equal(shown(), nil, 'a click on a window closes it')
  expect.truthy(string.find(physical.received(f), 'other +left button', 1, true), 'and reaches the window')
end)

test('a press on the launcher itself does not close it, and it opens as far away each time', function()
  physical.away(f)
  toggle()
  physical.run(f, 4)
  local _, first = corner()
  for index = 1, 3 do
    physical.over(f, assert(f.ui:node(PANEL, 'filter')))
    physical.click(f)
    physical.run(f, 2)
    expect.truthy(shown(), 'it stays')
    toggle()
    physical.run(f, 2)
    toggle()
    physical.run(f, 4)
    local _, distance = corner()
    expect.near(distance, first, 1e-3, `time {index}`)
  end
  toggle()
  physical.run(f, 2)
end)

test("over a monitor mirror the chord is the host desktop's", function()
  physical.point(f, 'mirror')
  physical.settle(f)
  physical.click(f)
  physical.received(f)
  toggle()
  physical.run(f, 2)
  expect.equal(shown(), nil)
  expect.truthy(string.find(physical.received(f), 'mirror +d', 1, true), 'the host has it')
end)

return test
