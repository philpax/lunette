-- Covers where the gizmo shows and what it takes: its handles draw on the selected panel and take a press where they
-- overlap its content while the content takes presses elsewhere, a handle stands for its panel,
-- frame axes move a turned panel along the workspace frame's axes, a curved panel's gizmo stands on the chord in front
-- of its centre, and a hidden gizmo or a transform-locked panel shows none.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local geometry = require '@lunette-plugins/manipulation/gizmo-geometry'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local handle = fixture.handle

local TURNED = lovr.math.newMat4():translate(0.1, 0.05, -1):rotate(0.4, 0, 1, 0)

local function near(actual: vector, wanted: vector, context: string): ()
  expect.near(vector.magnitude(actual - wanted), 0, 1e-5, context)
end

-- How many times a frame draws each primitive.
local function drawn(env: fixture.Fixture): { [string]: number }
  table.clear(env.native.events.draw)
  env.session:draw()
  local counts: { [string]: number } = {}
  for _, call in env.native.events.draw do
    local name = call[1] :: string
    counts[name] = (counts[name] or 0) + 1
  end
  return counts
end

-- How many button presses reached the windows' clients.
local function presses(env: fixture.Fixture): number
  local count = 0
  for _, event in env.native.events.input do
    if event[1] == 'button' and event[3] == true then
      count += 1
    end
  end
  return count
end

test('a handle takes a press where it overlaps the content, and the content takes presses elsewhere', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  local counts = drawn(env)
  expect.equal(counts.cone, 3, 'the gizmo draws three arrow heads')
  expect.equal(counts.torus, 3, 'three rings, each one torus')
  expect.equal(counts.plane, 3, 'three plane handles')
  expect.equal(counts.box, 1, 'a scale handle')
  expect.equal(counts.sphere, 1, 'and a done handle')
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  local arrow = fixture.middle(env:placement(panel), handle('move', 2))
  local _, _, behind = panel:raycast(vector.zero, vector.normalize(arrow))
  expect.truthy(behind ~= nil, "the arrow lies over the panel's content")
  env:point(pointer, arrow, false)
  expect.truthy(pointer.hovered ~= nil and pointer.hovered ~= panel :: any, 'the handle takes the hover')
  env:point(pointer, arrow, true)
  expect.truthy(pointer.session, 'and the press, which starts a drag')
  expect.equal(presses(env), 0, 'the content takes no press')
  env:point(pointer, arrow, false)
  local content = vector.create(-0.3, -0.2, -1)
  env:point(pointer, content, false)
  expect.equal(pointer.hovered, panel :: any, 'away from the handles the content takes the hover')
  env:point(pointer, content, true)
  expect.falsy(pointer.session, 'and the press starts no drag')
  expect.equal(presses(env), 1, 'but reaches the content')
  env:point(pointer, content, false)
  env:close()
end)

test('a handle stands for its panel and Select none also works over it', function()
  local env = fixture.new { entries = { 'bindings' } }
  local panel = env:window(1)
  env:select(panel)
  local mouse = env.service:newPointer(env.pointers, { kind = 'mouse' })
  env:point(mouse, fixture.middle(env:placement(panel), handle('move', 2)), false)
  local under = env.service:under 'mouse'
  local hovered = if under then under.surface else nil
  expect.truthy(hovered ~= nil and hovered ~= panel :: any, 'the cursor hovers a handle')
  expect.equal(assert(under).panel, panel :: any, 'the handle stands for its panel')
  env.native.events.held.lgui = true
  env.native.events.held.lshift = true
  env.native.events.held.a = true
  lovr.keypressed('lgui', 0, false)
  lovr.keypressed('lshift', 0, false)
  lovr.keypressed('a', 0, false)
  env.native.events.held.lgui = nil
  env.native.events.held.lshift = nil
  env.native.events.held.a = nil
  env.session:update(0.016)
  expect.equal(#env.selection:targets(), 0, 'Super+Shift+A clears the selection over the handle')
  env:close()
end)

test("with frame axes an arrow moves a turned panel along the workspace frame's axis", function()
  local env = fixture.new { config = { frameAxes = true } }
  local panel = env:window(2, TURNED)
  env:select(panel)
  local placement = env:placement(panel, true)
  near(placement.axes[1], vector.create(1, 0, 0), "the handles follow the frame's axes")
  local before = lovr.math.newMat4(panel.pose)
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  local from = fixture.middle(placement, handle('move', 1))
  env:drag(pointer, from, from + vector.create(0.05, 0, 0))
  near(facing.position(panel.pose), facing.position(before) + vector.create(0.05, 0, 0), "along the frame's x")
  expect.near(facing.twist(before, panel.pose, vector.create(0, 1, 0)), 0, 1e-6, 'and keeps its orientation')
  env:close()
end)

test('on a curved panel the gizmo stands on the chord through its edges, in front of its centre', function()
  local env = fixture.new()
  local curve = 1.5
  local panel = env:window(3, nil, curve, 0)
  env:select(panel)
  local placement = env:placement(panel)
  local chord = geometry.chord(panel.width, panel.height, curve, 0)
  expect.truthy(chord > 0.05, 'the chord lies well in front of the centre')
  expect.truthy(placement.centre.z > -1 + chord, 'the gizmo stands in front of the chord')
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  local arrow = fixture.middle(placement, handle('move', 1))
  env:point(pointer, arrow, false)
  expect.truthy(pointer.hovered ~= nil and pointer.hovered ~= panel :: any, 'a ray at an arrow meets the gizmo')
  local _, _, reached = panel:raycast(vector.zero, vector.normalize(arrow))
  expect.truthy(reached and (pointer.distance :: number) < reached, 'in front of the bent surface')
  local before = facing.position(panel.pose)
  env:drag(pointer, arrow, arrow + placement.axes[1] * 0.03)
  near(facing.position(panel.pose), before + placement.axes[1] * 0.03, 'and drags the panel along its axis')
  env:close()
end)

test('a hidden gizmo, or a transform-locked panel, shows no gizmo and takes no press', function()
  local env = fixture.new { config = { hidden = true } }
  local panel = env:window(4)
  env:select(panel)
  expect.equal(env:gizmos(), 0, 'a hidden gizmo offers no handles')
  expect.equal(drawn(env).cone, nil, 'and draws none')
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  local arrow = fixture.middle(env:placement(panel), handle('move', 1))
  env:point(pointer, arrow, false)
  expect.equal(pointer.hovered, panel :: any, 'the content takes the hover where a handle would be')
  env:close()
  local locked = fixture.new()
  local other = locked:window(5)
  locked:select(other)
  expect.equal(locked:gizmos(), 1, 'a selected panel shows its gizmo')
  other:setTransformLocked(locked.owner, true)
  locked.session:update(0.016)
  expect.equal(locked:gizmos(), 0, 'until the transform lock holds it')
  locked:close()
end)

return test
