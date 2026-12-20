-- Covers the order of constraint stages, assists against the session's own constraints, the proposal kinds, and the
-- protected boundary around stages and constraints.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local fixture = require './support/sessions'
local expect = testing.expect
local test = testing.suite()

type State = interaction.TargetState

local function at(x: number, y: number?): Mat4
  return lovr.math.newMat4():translate(x, y or 0, -2)
end

-- A stage that records its name and moves the proposal's position with `move`.
local function stage(
  log: { string },
  name: string,
  kind: interaction.StageKind,
  move: ((number, number, number) -> (number, number, number))?
): interaction.Stage
  return {
    kind = kind,
    run = function(_session: interaction.Session, state: State): State
      log[#log + 1] = name
      local pose = state.pose
      if not move or not pose then
        return state
      end
      local x, y, z = move(pose:getPosition())
      return { pose = lovr.math.newMat4():translate(x, y, z), scale = state.scale }
    end,
  }
end

local function onAxis(_x: number, y: number, z: number): (number, number, number)
  return 0, y, z
end

local function reports(f: fixture.Fixture, needle: string): number
  local count = 0
  for _, report in f:reports() do
    expect.truthy(report:find(needle, 1, true), report)
    count += 1
  end
  return count
end

test('stages run in composition order, and an assist stays within the session constraints', function()
  local f = fixture()
  local log: { string } = {}
  f.service:addStage(f.other, stage(log, 'late', 'constraint'))
  f.service:addStage(
    f.owner,
    stage(log, 'snap', 'assist', function(x: number, _y: number, z: number): (number, number, number)
      return x + 3, 1, z
    end)
  )
  local surface = f:surface()
  local control = assert(f.service:begin(f.owner, {
    target = f:target(surface),
    constraints = { { run = stage(log, 'axis', 'constraint', onAxis).run } },
  }))
  control:propose { pose = at(2) }
  expect.equal(table.concat(log, ' '), 'axis snap axis late', 'the earlier entry runs first whatever registered first')
  local x, y = surface.pose:getPosition()
  expect.near(x, 0, 1e-6, 'the assist cannot leave the axis')
  expect.near(y, 1, 1e-6, 'the assist acts within it')

  table.clear(log)
  control:propose({ pose = at(0, 0.5) }, 'exact')
  expect.equal(table.concat(log, ' '), 'axis late', 'an exact proposal skips the assist')
  expect.near(select(2, surface.pose:getPosition()), 0.5, 1e-6, 'the exact value stays')

  table.clear(log)
  control:setConstraints {}
  control:propose { pose = at(2) }
  expect.equal(table.concat(log, ' '), 'snap late', 'new constraints apply from the next proposal')
  expect.near((surface.pose:getPosition()), 5, 1e-6, 'without the axis, the assist moves freely')

  table.clear(log)
  control:propose({ pose = at(4) }, 'restore')
  expect.equal(#log, 0, 'a restore skips every stage')
  expect.near((surface.pose:getPosition()), 4, 1e-6, 'the restore applies as given')
  expect.raises(function()
    control:propose({ scale = -1 }, 'restore')
  end, 'positive finite width', "a restore still passes the target's limits")
  expect.raises(function()
    control:propose({ pose = at(1) }, 'sideways' :: any)
  end, 'motion, exact, or restore', 'an undeclared proposal kind')
  control:commit()
  f:close()
end)

test('a restarted owner keeps its stage ahead of a later entry, and an ended owner removes its stage', function()
  local f = fixture()
  local log: { string } = {}
  f.service:addStage(f.owner, stage(log, 'early', 'constraint'))
  f.service:addStage(f.other, stage(log, 'late', 'constraint'))
  local instance = assert(f.observed.instance)
  instance:requestReload {}
  f.session.runtime:drain()
  local restarted = assert(f.observed.context)
  expect.truthy(restarted ~= f.owner, 'the restart made a new owner')
  local service = assert(f.observed.service)
  service:addStage(restarted, stage(log, 'early', 'constraint'))
  local surface = f:surface()
  local control = assert(service:begin(restarted, { target = assert(service:targetFor(surface :: any)) }))
  control:propose { pose = at(1) }
  expect.equal(table.concat(log, ' '), 'early late', 'the restarted stage keeps its place')
  local stages = 0
  for _, registration in service:inspect().registrations do
    if registration.kind == 'stage' then
      stages += 1
    end
  end
  expect.equal(stages, 2, 'the restart removed the earlier registration')

  table.clear(log)
  assert(f.later.instance):disable()
  control:propose { pose = at(2) }
  expect.equal(table.concat(log, ' '), 'early', "the ended owner's stage no longer runs")
  expect.raises(function()
    service:addStage(restarted, { kind = 'nudge', run = function() end } :: any)
  end, 'constraint or an assist', 'an undeclared stage kind')
  control:commit()
  f:close()
end)

test('a failing stage or constraint is reported and skipped, and a nested proposal is refused', function()
  local f = fixture()
  local log: { string } = {}
  f.service:addStage(f.owner, {
    kind = 'constraint',
    run = function(): any
      log[#log + 1] = 'nothing'
      return nil
    end,
  })
  f.service:addStage(f.owner, {
    kind = 'assist',
    run = function(): State
      log[#log + 1] = 'raises'
      error('the stage broke', 0)
    end,
  })
  f.service:addStage(
    f.other,
    stage(log, 'level', 'constraint', function(x: number, _y: number, z: number): (number, number, number)
      return x, 1, z
    end)
  )
  local surface = f:surface()
  local control: interaction.SessionControl
  local nested = false
  control = assert(f.service:begin(f.owner, {
    target = f:target(surface),
    constraints = {
      {
        run = function(_session: interaction.Session, state: State): State
          if not nested then
            nested = true
            control:propose { pose = at(9) }
          end
          return state
        end,
      },
    },
  }))
  control:propose { pose = at(2) }
  expect.equal(table.concat(log, ' '), 'nothing raises level', 'every stage runs in order')
  local x, y = surface.pose:getPosition()
  expect.near(x, 2, 1e-6, 'the nested proposal applied nothing')
  expect.near(y, 1, 1e-6, 'the later stage still applies')
  expect.equal(reports(f, 'interaction: '), 3, 'the bad answer, the raise, and the nested proposal are reported')
  expect.truthy(control.session.live, 'the session continues')
  control:commit()
  f:close()
end)

return test
