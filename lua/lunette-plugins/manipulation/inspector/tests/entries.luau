-- Covers each entry of the Transform section in a window's Settings popup: what it reads, and the round trip of a
-- value entered through the virtual keyboard into the window's state, in a turned and offset workspace frame, in a
-- reclined one, and near and at the pole of pitch, where the turn about the up is all yaw. Each entry commits one
-- session, which enters the history.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local function near(actual: vector, wanted: vector, context: string): ()
  expect.near(vector.magnitude(actual - wanted), 0, 1e-4, context)
end

-- The window's yaw, pitch, and roll in degrees in the workspace frame.
local function angles(env: fixture.Fixture): (number, number, number)
  local yaw, pitch, roll = facing.angles(facing.orientation(env.window.pose))
  return math.deg(yaw), math.deg(pitch), math.deg(roll)
end

-- Enters a field and expects the entry to show the text it was given and to add one entry to the history.
local function enter(env: fixture.Fixture, field: string, text: string): ()
  local before = #env.history:view().entries
  env:enter(field, text)
  expect.equal(env:shown(field), text, `the {field} entry shows {text}`)
  expect.equal(#env.history:view().entries, before + 1, `the {field} entry commits one change`)
end

-- Enters a position and an orientation and checks them in the frame, and the runtime pose that the frame carries.
local function poseRoundTrip(env: fixture.Fixture): ()
  enter(env, 'x', '0.25')
  enter(env, 'y', '1.1')
  enter(env, 'z', '-1.5')
  near(facing.position(env.window.pose), vector.pack(0.25, 1.1, -1.5), 'the position is in the workspace frame')
  enter(env, 'yaw', '30')
  enter(env, 'pitch', '20')
  enter(env, 'roll', '-10')
  local yaw, pitch, roll = angles(env)
  expect.near(yaw, 30, 1e-3, 'the yaw')
  expect.near(pitch, 20, 1e-3, 'the pitch')
  expect.near(roll, -10, 1e-3, 'the roll')
  near(facing.position(env.window.pose), vector.pack(0.25, 1.1, -1.5), 'turning keeps the position')
  local wanted = lovr.math
    .newMat4(env.frame)
    :translate(0.25, 1.1, -1.5)
    :rotate(math.rad(30), 0, 1, 0)
    :rotate(math.rad(20), 1, 0, 0)
    :rotate(math.rad(-10), 0, 0, 1)
  local actual = { fixture.runtimePose(env):unpack(true) }
  for index, value in { wanted:unpack(true) } do
    expect.near(actual[index], value, 1e-4, `element {index} of the runtime pose that the frame carries`)
  end
end

test('the entries read the window and round-trip each field in a turned and offset frame', function()
  local frame = lovr.math.newMat4():translate(2, 0, 1):rotate(0.7, 0, 1, 0)
  local env = fixture.new { frame = frame }
  env:open()
  for field, text in
    {
      x = '0',
      y = '1.4',
      z = '-1.2',
      yaw = '0',
      pitch = '0',
      roll = '0',
      width = '0.8',
      factor = '1',
      contentWidth = '800',
      contentHeight = '600',
      density = '1000',
    }
  do
    expect.equal(env:shown(field), text, `the {field} entry reads the window`)
  end
  poseRoundTrip(env)
  enter(env, 'width', '1.2')
  expect.near(env.window.width, 1.2, 1e-6, 'the width is the size in metres')
  expect.equal(env:shown 'factor', '1.5', 'the factor is relative to the width when the popup opened')
  expect.equal(env:shown 'density', '666.67', 'and the density follows')
  enter(env, 'factor', '0.5')
  expect.near(env.window.width, 0.4, 1e-6, 'a factor scales from the width when the popup opened')
  env:enter('density', '1600')
  local asked = env.source.requests[#env.source.requests]
  expect.equal(
    `{asked.width}x{asked.height}`,
    '640x480',
    'a density asks the client for the content size that gives it'
  )
  env.running:step()
  expect.near(env.window.width, 0.4, 1e-6, 'and keeps the width while the client catches up')
  env.source:answer(640, 480)
  env.running:step()
  env.running:step()
  expect.near(env.window.width, 0.4, 1e-6, 'and once it has')
  expect.equal(env:shown 'density', '1600', 'the entry shows the density')
  env:enter('contentWidth', '800')
  env.source:answer(800, 480)
  env.running:step()
  env.running:step()
  env:enter('contentHeight', '600')
  env.source:answer(800, 600)
  env.running:step()
  env.running:step()
  env:enter('contentWidth', '1000')
  expect.equal(env.source.requests[#env.source.requests].width, 1000, 'a content width asks the client to resize')
  expect.equal(env.source.requests[#env.source.requests].height, 600, 'and keeps the height')
  env.source:answer(1000, 600)
  env.running:step()
  env.running:step()
  expect.equal(env:shown 'contentWidth', '1000', 'the entry follows the size the client commits')
  expect.near(env.window.width, 0.625, 1e-6, 'and the width follows it at the kept density')
  env:enter('contentHeight', '500')
  env.source:answer(1000, 500)
  env.running:step()
  env.running:step()
  expect.equal(env:shown 'contentHeight', '500', 'the content height round-trips')
  env:close()
end)

test('the position and orientation entries are in a reclined frame', function()
  -- A lying-down frame: its up points along runtime -Z, and its forward along runtime -Y.
  local frame = lovr.math.newMat4():rotate(math.pi / 2, 1, 0, 0)
  local env = fixture.new { frame = frame }
  env:open()
  expect.equal(env:shown 'y', '1.4', 'the height is along the reclined up')
  expect.equal(env:shown 'pitch', '0', 'an upright panel in the reclined frame has no pitch')
  poseRoundTrip(env)
  env:close()
end)

-- Expects the window's orientation to be the one that yaw, pitch, and roll in degrees give, to within a tolerance.
local function oriented(
  env: fixture.Fixture,
  yaw: number,
  pitch: number,
  roll: number,
  context: string,
  within: number?
): ()
  local wanted = { facing.fromAngles(math.rad(yaw), math.rad(pitch), math.rad(roll)):unpack(true) }
  local actual = { facing.orientation(env.window.pose):unpack(true) }
  for index, value in wanted do
    expect.near(actual[index], value, within or 1e-4, `{context}: element {index}`)
  end
end

test('the orientation entries hold near and at the pole of pitch, where the turn about the up is all yaw', function()
  local env = fixture.new()
  env:open()
  enter(env, 'yaw', '30')
  enter(env, 'roll', '10')
  -- Pitch shows tenths of a degree, and a front this near the pole has no defined roll, so the turn reads as yaw.
  env:enter('pitch', '89.95')
  oriented(env, 30, 89.95, 10, 'a pitch just short of the pole keeps the yaw and the roll it was entered with')
  local yaw, pitch, roll = angles(env)
  expect.near(pitch, 89.95, 1e-3, 'and reads back')
  expect.equal(env:shown 'pitch', '90', 'to a tenth of a degree')
  expect.equal(roll, 0, 'with its roll read as yaw')
  -- Within the pole's threshold a roll merges into yaw at the cost of the front's small distance from the pole.
  oriented(env, yaw, pitch, 0, 'which describes nearly the same orientation', 2e-3)
  expect.equal(env:shown 'roll', '0', 'so the roll entry shows none')
  enter(env, 'pitch', '90')
  yaw, pitch, roll = angles(env)
  expect.near(pitch, 90, 1e-3, 'a pitch at the pole round-trips')
  oriented(env, yaw, 90, roll, 'and the entries describe the orientation')
  enter(env, 'yaw', '45')
  oriented(env, 45, 90, 0, 'a yaw at the pole turns the panel about the up')
  expect.equal(env:shown 'pitch', '90', 'and keeps it at the pole')
  enter(env, 'pitch', '0')
  oriented(env, 45, 0, 0, 'leaving the pole stands the panel upright at the yaw')
  env:close()
end)

return test
