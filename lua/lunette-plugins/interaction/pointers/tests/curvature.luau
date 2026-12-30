-- Covers curvature as a target component: a session previews a panel's curve and axis, wraps the axis as the panel
-- stores it, and keeps the change as a commit only once it commits, so the panel's owner saves it then. A committed
-- bend enters the history, and undo keeps the restored curve as a commit too. A surface without a way to bend refuses
-- a curvature.
local testing = require '@testing'
local lunette = require '@lunette'
local panelsContract = require '@lunette-contracts/panels'
local interaction = require '@lunette-contracts/interaction'
local history = require '@lunette-contracts/history'
local expect = testing.expect
local test = testing.suite()

type Environment = {
  session: testing.Session,
  native: testing.Native,
  panels: testing.Observed<panelsContract.Service>,
  interaction: testing.Observed<interaction.Service>,
  history: history.Service,
  changes: number,
}

local function start(): Environment
  local native = testing.native()
  local seat = lunette.newSeat { name = 'curvature' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  local session = testing.start { 'theme', 'panels', 'drops', 'focus', 'surfaces', 'interaction', 'history' }
  local env: Environment = {
    session = session,
    native = native,
    panels = session:observe(panelsContract.capability),
    interaction = session:observe(interaction.capability),
    history = assert(session:observe(history.capability).service),
    changes = 0,
  }
  assert(env.panels.service):onCurveChanged(assert(env.panels.context), {
    run = function(): ()
      env.changes += 1
    end,
  })
  return env
end

local function begin(env: Environment, surface: interaction.Surface): interaction.SessionControl
  local service = assert(env.interaction.service)
  return assert(service:begin(assert(env.interaction.context), { target = assert(service:targetFor(surface)) }))
end

test('a session previews a curve, wraps its axis, and keeps it as a commit only when it commits', function()
  local env = start()
  local panel = assert(env.panels.service):fromWindow(assert(env.panels.context), env.native.newWindow(41), {
    pose = lovr.math.newMat4():translate(0, 0, -2),
    height = 1,
  })
  local target = assert(assert(env.interaction.service):targetFor(panel :: any))
  expect.truthy(target.supports.curvature, 'a native panel bends')
  local flat = assert(target:state().curvature, 'its state holds its curvature')
  expect.equal(flat.curve, 0, 'flat')

  local control = begin(env, panel :: any)
  local took = control:propose({ curvature = { curve = 0.5, axis = 3 * math.pi / 2 } }, 'motion')
  local wrapped = -math.pi / 2
  expect.near(assert(took.curvature).axis, wrapped, 1e-12, 'the axis wraps as the panel stores it')
  expect.equal(panel.curve, 0.5, 'the proposal bends the panel')
  expect.near(panel.curveAxis, wrapped, 1e-12, 'about the wrapped axis')
  expect.equal(env.changes, 0, 'a preview is not kept')
  control:commit()
  expect.equal(env.changes, 1, 'the commit keeps it once')

  local entry = env.history:view().entries[1]
  expect.equal(entry.label, 'bend Fixture window', 'the bend enters the history')
  local before = entry.changes[1].before :: any
  local after = entry.changes[1].after :: any
  expect.equal(before.curvature.curve, 0, 'from flat')
  expect.equal(after.curvature.curve, 0.5, 'to the bend')
  expect.near(after.curvature.axis, wrapped, 1e-12, 'about its axis')
  expect.equal(before.pose, nil, 'and nothing else')

  expect.equal(env.history:undo().kind, 'applied', 'undo applies')
  expect.equal(panel.curve, 0, 'undo flattens the panel')
  expect.equal(env.changes, 2, 'and keeps the restored curve as a commit')

  local cancelled = begin(env, panel :: any)
  cancelled:propose { curvature = { curve = -0.3, axis = 0 } }
  expect.equal(panel.curve, -0.3, 'a second session bends it')
  cancelled:cancel 'user'
  expect.equal(panel.curve, 0, 'its cancellation restores the curve')
  expect.equal(env.changes, 2, 'and keeps nothing')
  env.session:close()
end)

test('a surface without a way to bend refuses a curvature', function()
  local env = start()
  local surface = {
    dead = false,
    hidden = false,
    pose = lovr.math.newMat4():translate(0, 0, -2),
    raycast = function(): (number?, number?, number?)
      return nil, nil, nil
    end,
    setPose = function(self: any, pose: Mat4): ()
      self.pose:set(pose)
    end,
  }
  local target = assert(assert(env.interaction.service):targetFor(surface :: any))
  expect.falsy(target.supports.curvature, 'it does not bend')
  expect.equal(target:state().curvature, nil, 'and reports no curvature')
  local control = begin(env, surface :: any)
  local ok, failure = pcall(control.propose, control, { curvature = { curve = 0.5, axis = 0 } })
  expect.falsy(ok, 'a curvature proposal raises')
  expect.truthy(string.find(tostring(failure), 'cannot bend', 1, true), tostring(failure))
  control:cancel 'user'
  env.session:close()
end)

return test
