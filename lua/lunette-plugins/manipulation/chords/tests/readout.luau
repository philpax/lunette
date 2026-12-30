-- Covers the readout of a keyboard manipulation: its line names the operation, the constraint and whose axes it
-- follows, and the typed value or the amount of the latest proposal; it stands below the panel facing the head at a
-- constant angular size; and it draws only while a manipulation is live.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local modal = require '../private/modal'
local readout = require '../private/readout'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local function state(mode: modal.Mode, keys: { string }): modal.State
  local made = modal.new(mode)
  for _, key in keys do
    local axis = modal.axisOf(string.lower(key) :: KeyCode)
    if axis then
      modal.constrain(made, axis, key ~= string.lower(key))
    else
      modal.type(made, key)
    end
  end
  return made
end

test('the line names the operation, its constraint and axes, and the typed value or the amount', function()
  local cases: { { any } } = {
    { 'move', {}, 0, 'Move: 0.000 m' },
    { 'move', { 'x' }, 0.25, 'Move along X (panel): 0.250 m' },
    { 'move', { 'x', 'x' }, -0.1, 'Move along X (workspace): -0.100 m' },
    { 'move', { 'X', 'X', '1', '.', '5' }, 0, 'Move in the YZ plane (workspace): [1.5] m' },
    { 'rotate', { 'z', '-', '9', '0' }, 0, 'Rotate about Z (panel): [-90]°' },
    { 'rotate', { 'Y' }, 12.34, 'Rotate in the XZ plane (panel): 12.3°' },
    { 'rotate', {}, 0, 'Rotate: 0.0°' },
    { 'scale', { '-' }, 1, 'Scale: ×[-]' },
    { 'scale', {}, 1.25, 'Scale: ×1.250' },
  }
  for _, case in cases do
    local made = state(case[1] :: modal.Mode, case[2] :: { string })
    expect.equal(readout.text(made, case[3] :: number), case[4], 'the readout line')
  end
end)

test('the readout stands below the panel as the viewer sees it, facing the head at a constant angular size', function()
  local up = vector.pack(0, 1, 0)
  local near = readout.place(lovr.math.newMat4():translate(0, 0, -1), 0.8, 0.6, vector.zero, up)
  local far = readout.place(lovr.math.newMat4():translate(0, 0, -2), 0.8, 0.6, vector.zero, up)
  local position = facing.position(near)
  expect.truthy(position.y < -0.3, 'below the lower edge')
  expect.near(position.x, 0, 1e-6, 'and centred under the panel')
  local fx, fy, fz = near:mul(0, 0, 1, 0)
  local front = vector.normalize(vector.pack(fx, fy, fz))
  expect.near(vector.dot(front, vector.normalize(-position)), 1, 1e-4, 'facing the head')
  local nearScale, farScale = facing.scale(near), facing.scale(far)
  expect.near(farScale.y / nearScale.y, 2, 1e-3, 'twice as large twice as far, so its angular size holds')
  local tilted =
    readout.place(lovr.math.newMat4():translate(0, 0, -1):rotate(math.pi / 4, 0, 0, 1), 0.8, 0.6, vector.zero, up)
  local corner = (0.8 + 0.6) / 2 * math.sqrt(0.5)
  expect.truthy(facing.position(tilted).y < -corner, "below a turned panel's lowest corner")
  expect.near(facing.position(tilted).x, 0, 1e-6, 'and still centred under it')
  local away = readout.place(lovr.math.newMat4():translate(0, 0, -1), 0.8, 0.6, nil, up)
  expect.truthy(facing.position(away).y < -0.3, 'without a tracked head it stands below the lower edge')
end)

-- The lines that the readout drew in the last draw.
local function drawn(env: fixture.Fixture): { string }
  table.clear(env.native.events.draw)
  env.session:draw()
  local lines: { string } = {}
  for _, call in env.native.events.draw do
    if call[1] == 'text' and type(call[2]) == 'string' then
      table.insert(lines, call[2] :: string)
    end
  end
  return lines
end

test('the readout draws the live manipulation and nothing once it ends', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:select(panel)
  expect.equal(#drawn(env), 0, 'nothing draws before a manipulation')
  env:chord 'g'
  expect.equal(table.concat(drawn(env), '|'), 'Move: 0.000 m', 'a manipulation draws its readout')
  env:press { 'x' }
  env:type '0.5'
  expect.equal(table.concat(drawn(env), '|'), 'Move along X (panel): [0.5] m', 'which follows its keys')
  env:press { 'return' }
  expect.equal(#drawn(env), 0, 'and stops once it ends')
  env:close()
end)

return test
