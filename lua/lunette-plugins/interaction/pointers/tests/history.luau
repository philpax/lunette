-- Covers the interaction service as a history producer: a commit records only the changed components, undo and redo
-- apply as sessions that commit at once and record nothing, the check refuses a hidden, locked, busy, or changed panel,
-- a closed panel leaves the history, entries wait for the producer through its restart, a toolkit panel is found
-- through the surfaces service, and an undo commits a coalescing session first.
local testing = require '@testing'
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local panelsContract = require '@lunette-contracts/panels'
local interaction = require '@lunette-contracts/interaction'
local history = require '@lunette-contracts/history'
local workspaces = require '@lunette-contracts/workspaces'
local drops = require '@lunette-contracts/drops'
local surfaces = require '@lunette-contracts/surfaces'
local expect = testing.expect
local test = testing.suite()

type Environment = {
  session: testing.Session,
  native: testing.Native,
  panels: testing.Observed<panelsContract.Service>,
  interaction: testing.Observed<interaction.Service>,
  history: history.Service,
  -- The toolkit surfaces that the test's offer lists.
  offered: { interaction.Surface },
  drops: number,
  windows: number,
}

local function start(withWorkspaces: boolean?): Environment
  local native = testing.native()
  local seat = lunette.newSeat { name = 'history-producer' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  local entries: { testing.Entry } = { 'theme', 'panels', 'drops', 'focus', 'surfaces', 'interaction', 'history' }
  if withWorkspaces then
    table.insert(entries, 'frame')
    table.insert(entries, 'desktop/workspaces')
  end
  local session = testing.start(entries)
  local env: Environment = {
    session = session,
    native = native,
    panels = session:observe(panelsContract.capability),
    interaction = session:observe(interaction.capability),
    history = assert(session:observe(history.capability).service),
    offered = {},
    drops = 0,
    windows = 40,
  }
  -- Each activation of the surfaces service receives the offer again.
  session:use(plugin.consumer<<{}, {}>>({
    name = 'testing/history-toolkit',
    requires = { surfaces.capability },
    init = function(context: plugin.Context, _settings: {}): ()
      local service: surfaces.Service = context:require(surfaces.capability)
      service:offer(context, {
        name = 'history-toolkit',
        list = function(): { interaction.Surface }
          return table.clone(env.offered)
        end,
      })
    end,
  }).definition)
  local observed = session:observe(drops.capability)
  assert(observed.service):onDropped(assert(observed.context), {
    run = function(_drop: drops.Drop): ()
      env.drops += 1
    end,
  })
  return env
end

local function panel(env: Environment): panelsContract.Panel
  env.windows += 1
  return assert(env.panels.service):fromWindow(assert(env.panels.context), env.native.newWindow(env.windows), {
    pose = lovr.math.newMat4():translate(0, 0, -2),
    height = 1,
  })
end

local function begin(env: Environment, surface: interaction.Surface): interaction.SessionControl
  local service = assert(env.interaction.service)
  return assert(service:begin(assert(env.interaction.context), { target = assert(service:targetFor(surface)) }))
end

-- Moves the surface to x in one committed session.
local function move(env: Environment, surface: interaction.Surface, x: number): ()
  local control = begin(env, surface)
  control:propose { pose = lovr.math.newMat4():translate(x, 0, -2) }
  control:commit()
end

local function x(surface: interaction.Surface): number
  return (assert(surface.pose):getPosition())
end

local function reason(outcome: history.Outcome): string?
  return if outcome.kind == 'refused' then outcome.reason else nil
end

type Toolkit = {
  dead: boolean,
  hidden: boolean,
  placementKey: string?,
  pose: Mat4,
  raycast: (Toolkit) -> (number?, number?, number?),
  setPose: (Toolkit, Mat4) -> (),
}

-- A movable toolkit surface at the origin of x, remembered by the key.
local function toolkit(key: string?): Toolkit
  return {
    dead = false,
    hidden = false,
    placementKey = key,
    pose = lovr.math.newMat4():translate(0, 0, -2),
    raycast = function(_self: Toolkit): (number?, number?, number?)
      return nil, nil, nil
    end,
    setPose = function(self: Toolkit, pose: Mat4): ()
      self.pose:set(pose)
    end,
  }
end

local function restart(env: Environment, entry: string, during: (() -> ())?): ()
  local instance = env.session.instances[entry]
  instance:disable()
  env.session.runtime:drain()
  if during then
    during()
  end
  instance:enable()
  env.session.runtime:drain()
end

test('a commit records its changed components, and undo and redo apply as sessions that commit at once', function()
  local env = start()
  local moved = panel(env)
  move(env, moved :: any, 1)
  local view = env.history:view()
  expect.equal(#view.entries, 1, 'the commit records one entry')
  local entry = view.entries[1]
  expect.equal(entry.label, 'move Fixture window', 'named for the change and the panel')
  local change = entry.changes[1]
  expect.equal(change.kind, 'lunette/manipulation')
  expect.equal(change.subject, 'window/' .. moved.source.id, 'the subject is the window identity')
  local before = change.before :: { [string]: unknown }
  expect.equal(#(before.pose :: { number }), 16, 'the pose is plain data')
  expect.equal(before.scale, nil, 'an unchanged component is not recorded')

  local drops = env.drops
  expect.equal(env.history:undo().kind, 'applied')
  expect.near(x(moved :: any), 0, 1e-6, 'undo restores the pose')
  expect.equal(env.drops, drops + 1, 'the applying session publishes a drop')
  expect.falsy(assert(env.interaction.service):sessionOf(assert(env.interaction.service):targetFor(moved :: any)))
  expect.equal(#env.history:view().entries, 1, 'the applying session records nothing')
  expect.equal(env.history:redo().kind, 'applied')
  expect.near(x(moved :: any), 1, 1e-6, 'redo applies the pose again')

  local scaled = panel(env)
  local control = begin(env, scaled :: any)
  control:propose { scale = 3 }
  control:commit()
  local values = env.history:view().entries[2].changes[1].after :: { [string]: unknown }
  expect.equal(values.scale, 3, 'a scale records the scale')
  expect.equal(values.pose, nil, 'and not the pose')
  expect.equal(entry.label, 'move Fixture window')
  expect.equal(env.history:view().entries[2].label, 'scale Fixture window')
  env.session:close()
end)

test('manipulation undo and redo identify an inactive workspace', function(): ()
  local env = start(true)
  local ws = assert(env.session:observe(workspaces.capability).service)
  local main = ws:active().id
  local hidden = ws:create().id
  local moved = panel(env)
  move(env, moved :: any, 1)
  ws:activate(main)
  expect.equal(reason(env.history:undo()), 'the panel is in an unnamed workspace')
  ws:activate(hidden)
  expect.equal(env.history:undo().kind, 'applied')
  ws:rename(hidden, 'Writing')
  ws:activate(main)
  expect.equal(reason(env.history:redo()), "the panel is in workspace 'Writing'")
  env.session:close()
end)

test('the check refuses a hidden, locked, or busy panel, or one that another writer changed', function()
  local env = start()
  local owner = assert(env.panels.context)
  local moved = panel(env)
  move(env, moved :: any, 1)
  local hidden = moved:setHidden(owner, true)
  expect.equal(reason(env.history:undo()), 'the panel is hidden')
  hidden:dispose()
  moved:setTransformLocked(owner, true)
  expect.equal(reason(env.history:undo()), 'the panel is locked')
  moved:setTransformLocked(owner, false)
  local control = begin(env, moved :: any)
  expect.equal(reason(env.history:undo()), 'the panel is being moved')
  control:cancel 'user'
  moved:setPose(lovr.math.newMat4():translate(3, 0, -2))
  expect.equal(reason(env.history:undo()), 'the panel has changed since', 'another writer moved it')
  expect.near(x(moved :: any), 3, 1e-6, "undo leaves the other writer's change")
  moved:setPose(lovr.math.newMat4():translate(1, 0, -2))
  expect.equal(env.history:undo().kind, 'applied', 'undo applies once the panel holds the expected pose')
  expect.near(x(moved :: any), 0, 1e-6)
  env.session:close()
end)

test("a closed panel's entries leave the history, so undo reaches the entry before them", function()
  local env = start()
  local kept, closing = panel(env), panel(env)
  move(env, kept :: any, 1)
  move(env, closing :: any, 2)
  closing:destroy(assert(env.panels.context))
  expect.equal(#env.history:view().entries, 1, 'the closed panel drops its entry')
  expect.equal(env.history:undo().kind, 'applied')
  expect.near(x(kept :: any), 0, 1e-6, 'undo reverts the remaining entry')
  env.session:close()
end)

test('entries are refused while the interaction service is stopped and apply once it starts again', function()
  local env = start()
  local moved = panel(env)
  move(env, moved :: any, 1)
  env.session.instances.interaction:disable()
  env.session.runtime:drain()
  expect.equal(reason(env.history:undo()), 'nothing applies lunette/manipulation changes now')
  env.session.instances.interaction:enable()
  env.session.runtime:drain()
  expect.equal(env.history:undo().kind, 'applied', 'the restarted producer finds the panel by its identity')
  expect.near(x(moved :: any), 0, 1e-6)
  env.session:close()
end)

test('a toolkit surface is a subject by its placement key, and leaves the history when it closes', function()
  local env = start()
  local surface = toolkit 'notes'
  local unkeyed = toolkit(nil)
  move(env, unkeyed :: any, 1)
  expect.equal(#env.history:view().entries, 0, 'a surface without a stable identity records nothing')

  move(env, surface :: any, 1)
  move(env, surface :: any, 2)
  expect.equal(env.history:view().entries[1].changes[1].subject, 'toolkit/notes')
  expect.equal(env.history:view().entries[1].label, 'move panel')
  surface.dead, surface.hidden = true, true
  expect.equal(reason(env.history:undo()), 'the panel is hidden', 'a hidden toolkit panel is refused')
  surface.hidden = false
  expect.equal(env.history:undo().kind, 'empty', 'a closed one leaves the history and blocks nothing')
  expect.equal(#env.history:view().entries, 0)
  env.session:close()
end)

test('a restarted producer finds a toolkit panel through the surfaces service', function()
  local env = start()
  local notes = toolkit 'notes'
  table.insert(env.offered, notes :: any)
  move(env, notes :: any, 1)
  restart(env, 'interaction')
  expect.equal(env.history:undo().kind, 'applied', 'the offered panel is found by its placement key')
  expect.near(x(notes :: any), 0, 1e-6, 'undo restores its pose')
  env.session:close()
end)

test('a toolkit panel that closes while the interaction service is stopped never blocks undo', function()
  local env = start()
  local kept = panel(env)
  local notes = toolkit 'notes'
  table.insert(env.offered, notes :: any)
  move(env, kept :: any, 1)
  move(env, notes :: any, 1)
  restart(env, 'interaction', function(): ()
    notes.dead = true
    table.clear(env.offered)
  end)
  expect.equal(env.history:undo().kind, 'applied', 'the closed panel is answered as closed, and undo goes on')
  expect.near(x(kept :: any), 0, 1e-6, 'undo reverts the entry before it')
  local view = env.history:view()
  expect.equal(#view.entries, 1, "the closed panel's entry leaves the history")
  expect.equal(view.entries[1].changes[1].subject, 'window/' .. kept.source.id)
  env.session:close()
end)

test('a toolkit panel that exists but is not offered is refused rather than closed', function()
  local env = start()
  local notes = toolkit 'notes'
  table.insert(env.offered, notes :: any)
  move(env, notes :: any, 1)
  notes.dead, notes.hidden = true, true
  table.clear(env.offered)
  expect.equal(reason(env.history:undo()), 'the panel is hidden', 'a seen panel that its owner stops offering')

  restart(env, 'interaction')
  table.insert(env.offered, notes :: any)
  expect.equal(reason(env.history:undo()), 'the panel is hidden', 'an offer that lists the panel while hidden')
  table.clear(env.offered)

  restart(env, 'surfaces', function(): ()
    restart(env, 'interaction')
    expect.equal(reason(env.history:undo()), 'the panel is not available', 'nothing lists toolkit panels')
  end)
  expect.equal(#env.history:view().entries, 1, 'the entry stays while the panel is hidden or unlisted')

  notes.dead, notes.hidden = false, false
  table.insert(env.offered, notes :: any)
  expect.equal(env.history:undo().kind, 'applied', 'the entry applies once the panel is shown again')
  expect.near(x(notes :: any), 0, 1e-6)
  env.session:close()
end)

test('an undo commits a coalescing session first and then reverts its change', function()
  local env = start()
  local moved = panel(env)
  local service = assert(env.interaction.service)
  local control = assert(service:begin(assert(env.interaction.context), {
    target = assert(service:targetFor(moved :: any)),
    coalesce = true,
  }))
  control:propose { pose = lovr.math.newMat4():translate(1, 0, -2) }
  local outcome = env.history:undo()
  expect.equal(outcome.kind, 'applied', 'the undo applies the coalesced change')
  expect.falsy(control.session.live, 'the coalescing session committed first')
  expect.near((moved.pose:getPosition()), 0, 1e-6, 'and the undo reverted it')
  env.session:close()
end)

test('a group records identified members together and undo refuses the whole entry while one is hidden', function()
  local env = start()
  local service = assert(env.interaction.service)
  local owner = assert(env.interaction.context)
  local panelsOwner = assert(env.panels.context)
  local left, right, anonymous = panel(env), panel(env), toolkit(nil)
  left:setPose(lovr.math.newMat4():translate(-1, 0, -2))
  right:setPose(lovr.math.newMat4():translate(1, 0, -2))
  local group = assert(service:groupTarget {
    assert(service:targetFor(left :: any)),
    assert(service:targetFor(right :: any)),
    assert(service:targetFor(anonymous :: any)),
  })
  local control = assert(service:begin(owner, { target = group }))
  control:propose { pose = lovr.math.newMat4():translate(3, 0, -2) }
  control:commit()
  local entries = env.history:view().entries
  expect.equal(#entries, 1)
  expect.equal(#entries[1].changes, 2, 'the entry omits the member without a stable identity')
  expect.equal(env.drops, 3, 'even the anonymous surface reports its drop')
  local hidden = right:setHidden(panelsOwner, true)
  expect.equal(reason(env.history:undo()), 'the panel is hidden')
  expect.equal(x(left :: any), 2, 'undo does not apply the earlier, ready member')
  expect.equal(x(right :: any), 4)
  expect.equal(env.drops, 3, 'a refused undo publishes no drop')
  hidden:dispose()
  expect.equal(env.history:undo().kind, 'applied')
  expect.equal(x(left :: any), -1)
  expect.equal(x(right :: any), 1)
  expect.equal(x(anonymous :: any), 3)
  expect.equal(env.drops, 5)
  expect.equal(env.history:redo().kind, 'applied')
  expect.equal(x(left :: any), 2)
  expect.equal(x(right :: any), 4)
  expect.equal(env.drops, 7)
  env.session:close()
end)

return test
