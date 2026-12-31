-- Covers the bend of a panel that a session scales: the panel turns through the angle that it had, whichever way it
-- bends and whether it scales alone or in a group; a cancellation and an undo restore the exact curve; the commit keeps
-- the curve once; and a resize or an owner's own size leaves the curve alone.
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
  local seat = lunette.newSeat { name = 'scaled-bend' }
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

local function window(env: Environment, id: number, curve: number, axis: number?): panelsContract.Panel
  return assert(env.panels.service):fromWindow(assert(env.panels.context), env.native.newWindow(id), {
    pose = lovr.math.newMat4():translate(id, 0, -2),
    width = 1.1,
    curve = curve,
    curveAxis = axis,
  })
end

local function targetOf(env: Environment, panel: panelsContract.Panel): interaction.Target
  return assert(assert(env.interaction.service):targetFor(panel :: any))
end

local function begin(env: Environment, target: interaction.Target): interaction.SessionControl
  return assert(assert(env.interaction.service):begin(assert(env.interaction.context), { target = target }))
end

-- The angle that the panel turns through is proportional to this.
local function turn(panel: panelsContract.Panel): number
  return panel.curve * panel.width
end

test('a scale up or down keeps the angle that a panel turns through', function()
  local env = start()
  for index, bend in { { 0.7, 0 }, { -0.7, 0 }, { 0.7, math.pi / 3 } } do
    local panel = window(env, 40 + index, bend[1], bend[2])
    local angle, axis = turn(panel), panel.curveAxis
    local control = begin(env, targetOf(env, panel))
    for _, width in { 1.3, 2.2, 0.4, 3.3 } do
      local took = control:propose { scale = width }
      expect.near(panel.width, width, 1e-12, 'the scale applies')
      expect.near(turn(panel), angle, 1e-12, `the angle at {width} m`)
      expect.equal(assert(took.curvature).curve, panel.curve, 'the session reports the curve that it took')
    end
    expect.equal(panel.curveAxis, axis, 'about the same axis')
    control:commit()
    expect.near(panel.curve, bend[1] / 3, 1e-12, 'three times the width has a third of the curve')
  end
  env.session:close()
end)

test('a cancelled scale and one that returns to its start restore the exact curve', function()
  local env = start()
  local panel = window(env, 41, 0.7)
  local cancelled = begin(env, targetOf(env, panel))
  for _, width in { 1.7, 0.3, 2.9 } do
    cancelled:propose { scale = width }
  end
  cancelled:cancel 'user'
  expect.equal(panel.curve, 0.7, 'the cancellation restores the curve')
  expect.equal(panel.width, 1.1, 'with the width')
  expect.equal(env.changes, 0, 'and keeps nothing')

  local returned = begin(env, targetOf(env, panel))
  for _, width in { 1.7, 0.3, 1.1 } do
    returned:propose { scale = width }
  end
  returned:commit()
  expect.equal(panel.curve, 0.7, 'the width at the start has the curve at the start')
  expect.equal(#env.history:view().entries, 0, 'so nothing changed')
  env.session:close()
end)

test('a committed scale keeps its curve once and enters the history as a scale, which undo and redo apply', function()
  local env = start()
  local panel = window(env, 41, 0.7)
  local control = begin(env, targetOf(env, panel))
  control:propose { scale = 1.9 }
  control:propose { scale = 2.3 }
  expect.equal(env.changes, 0, 'a live scale is not kept')
  control:commit()
  expect.equal(env.changes, 1, 'the commit keeps the curve once')
  local scaled = panel.curve
  local entries = env.history:view().entries
  expect.equal(#entries, 1, 'one entry')
  expect.equal(entries[1].label, 'scale Fixture window', 'which is a scale')
  expect.equal(env.history:undo().kind, 'applied', 'undo applies')
  expect.equal(panel.curve, 0.7, 'and restores the exact curve')
  expect.equal(panel.width, 1.1, 'with the width')
  expect.equal(env.changes, 2, 'which it keeps')
  expect.equal(env.history:redo().kind, 'applied', 'redo applies')
  expect.equal(panel.curve, scaled, 'and gives the scaled curve again')
  env.session:close()
end)

test('a scale of a flat panel and a move of a bent one leave the curve out', function()
  local env = start()
  local flat = window(env, 41, 0)
  local scaled = begin(env, targetOf(env, flat))
  scaled:propose { scale = 2 }
  scaled:commit()
  expect.equal(flat.curve, 0, 'the flat panel stays flat')
  local bent = window(env, 42, 0.7)
  local moved = begin(env, targetOf(env, bent))
  -- A two-handed grab gives the width with each pose, which is the width at the start until the hands part.
  moved:propose { pose = lovr.math.newMat4():translate(0, 1, -2), scale = 1.1 }
  bent:setCurve(0.2)
  moved:cancel 'user'
  expect.equal(bent.curve, 0.2, 'a session that did not scale leaves what the owner set meanwhile')
  expect.equal(env.changes, 0, 'and neither keeps a curve')
  env.session:close()
end)

test('a scale after a bend in the same session keeps the angle of that bend', function()
  local env = start()
  local panel = window(env, 41, 0.7)
  local control = begin(env, targetOf(env, panel))
  control:propose { scale = 2.2 }
  control:propose { curvature = { curve = 0.5, axis = 0 } }
  control:propose { scale = 1.1 }
  expect.near(turn(panel), 0.5 * 2.2, 1e-12, 'the angle that the bend gave')
  control:cancel 'user'
  expect.equal(panel.curve, 0.7, 'the cancellation restores the curve at the start')
  env.session:close()
end)

test('a group scale keeps the angle of each member, and its cancellation restores each exact curve', function()
  local env = start()
  local first, second, flat = window(env, 41, 0.7), window(env, 42, -0.3, math.pi / 4), window(env, 43, 0)
  local service = assert(env.interaction.service)
  local group = assert(service:groupTarget { targetOf(env, first), targetOf(env, second), targetOf(env, flat) })
  local angles = { turn(first), turn(second) }
  local cancelled = begin(env, group)
  cancelled:propose { scale = 2.7 }
  cancelled:propose { scale = 1.9 }
  expect.near(turn(first), angles[1], 1e-12, 'the first angle')
  expect.near(turn(second), angles[2], 1e-12, 'the second angle')
  expect.equal(flat.curve, 0, 'the flat member stays flat')
  cancelled:cancel 'user'
  expect.equal(first.curve, 0.7, 'the first curve is restored')
  expect.equal(second.curve, -0.3, 'and the second')

  local committed = begin(env, group)
  committed:propose { scale = 2.7 }
  committed:commit()
  expect.near(turn(first), angles[1], 1e-12, 'the commit keeps the angle')
  expect.equal(env.changes, 2, 'and keeps the curve of each bent member')
  expect.equal(env.history:undo().kind, 'applied', 'undo applies')
  expect.equal(first.curve, 0.7, 'and restores the first exact curve')
  expect.equal(second.curve, -0.3, 'and the second')
  env.session:close()
end)

test('a resize keeps the radius, as a wider curved monitor does', function()
  local env = start()
  local panel = window(env, 41, 0.7)
  local size = assert(targetOf(env, panel):state().contentSize)
  local control = begin(env, targetOf(env, panel))
  control:propose { contentSize = { width = size.width * 2, height = size.height } }
  control:commit()
  expect.equal(panel.curve, 0.7, 'the curve stays')
  expect.equal(env.changes, 0, 'so there is none to keep')

  local dense = begin(env, targetOf(env, panel))
  dense:propose { contentSize = { width = 300, height = 200 }, scale = panel.width }
  expect.equal(panel.curve, 0.7, 'and a change of density keeps the size in metres and the curve')
  dense:cancel 'user'
  env.session:close()
end)

test('a size that an owner sets, as a restore does, leaves the stored curve', function()
  local env = start()
  local panel = window(env, 41, 0.7)
  panel:setSize(3)
  expect.equal(panel.curve, 0.7, 'the curve stays')
  env.session:close()
end)

return test
