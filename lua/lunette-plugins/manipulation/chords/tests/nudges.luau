-- Covers the nudges: with a selection, Super and an arrow key move the selected panel by one increment within its own
-- plane, and Super and Page Up or Page Down move it in depth; consecutive nudges extend one coalescing session that
-- commits after the coalescing interval as one history entry; a nudge is an exact proposal, which alignment snapping
-- leaves alone, and the broker consumes a held chord's repeats without nudging again; and without a selection the
-- chords reach the focused route.
local testing = require '@testing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local near, position = fixture.near, fixture.position

-- A panel one metre ahead, turned so that its own axes differ from the workspace frame's.
local TURNED = lovr.math.newMat4():translate(0, 0, -1):rotate(0.4, 0, 1, 0)

local function axisOf(pose: Mat4, x: number, y: number, z: number): vector
  local dx, dy, dz = pose:mul(x, y, z, 0)
  return vector.normalize(vector.pack(dx, dy, dz))
end

test('each nudge moves the selected panel one increment along its own axes, and a burst is one entry', function()
  local env = fixture.new { config = { nudge = 0.02 } }
  local panel = env:window(1, TURNED)
  env:select(panel)
  local start = vector.pack(0, 0, -1)
  local right, up, front = axisOf(TURNED, 1, 0, 0), axisOf(TURNED, 0, 1, 0), axisOf(TURNED, 0, 0, 1)
  local cases: { { any } } = {
    { 'right', right },
    { 'right', right * 2 },
    { 'left', right },
    { 'up', right + up },
    { 'down', right },
    { 'pageup', right - front },
    { 'pagedown', right },
  }
  local session = nil
  for _, case in cases do
    local key, offset = case[1] :: KeyCode, case[2] :: vector
    env:chord(key)
    near(position(panel.pose), start + offset * 0.02, `Super+{key} nudges the panel along its own axes`)
    local live = assert(fixture.sessionOf(env, panel), 'through a live session')
    session = session or live
    expect.equal(live, session, 'which every nudge of the burst extends')
  end
  expect.equal(#env.history:view().entries, 0, 'the burst records nothing while it lasts')
  env.session:update(0.6)
  expect.falsy(assert(session).live, 'the session commits once the coalescing interval passes')
  expect.equal(#env.history:view().entries, 1, 'as one history entry')
  expect.equal(env.history:undo().kind, 'applied', 'which one undo reverts')
  near(position(panel.pose), start, 'to where the burst started')
  env:chord 'up'
  local next = assert(fixture.sessionOf(env, panel), 'a nudge after the commit starts a new session')
  expect.truthy(next ~= session)
  env.session:update(0.6)
  expect.equal(#env.history:view().entries, 1, 'whose entry replaces the undone one')
  env:close()
end)

test('a nudge is exact, so alignment snapping leaves it alone, and a held chord nudges once', function()
  local env = fixture.new { entries = { 'desktop/snapping' } }
  local panel = env:window(1)
  -- A neighbour whose left edge lies a centimetre and a half right of the panel's right edge, so each nudge ends
  -- within snapping reach of it.
  env:window(2, lovr.math.newMat4():translate(0.815, 0, -1))
  env:select(panel)
  env:chord 'right'
  near(position(panel.pose), vector.pack(0.01, 0, -1), 'a nudge stops short of the snap')
  env.native.events.held.lgui = true
  env.native.events.held.right = true
  lovr.keypressed('right', 0, false)
  lovr.keypressed('right', 0, true)
  env.native.events.held.lgui = nil
  env.native.events.held.right = nil
  env.session:update(0.016)
  near(position(panel.pose), vector.pack(0.02, 0, -1), 'and the next one passes it, while its repeat nudges nothing')
  env:close()
end)

test('without a selection the nudge chords do nothing and reach the focused route', function()
  local env = fixture.new()
  local panel = env:window(1)
  env:chord 'right'
  near(position(panel.pose), vector.pack(0, 0, -1), 'the panel stays put')
  expect.equal(fixture.sessionOf(env, panel), nil, 'without a session')
  expect.truthy(table.find(env.delivered, 'right'), 'and the chord reaches the focused route')
  env:close()
end)

return test
