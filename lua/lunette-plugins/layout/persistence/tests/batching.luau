-- Covers save coalescing and lifecycle flushes through the persistence entry.

local testing = require '@testing'
local arrangement = require '@lunette-contracts/arrangement'
local drops = require '@lunette-contracts/drops'
local frame = require '@lunette-contracts/frame'
local history = require '@lunette-contracts/history'
local interaction = require '@lunette-contracts/interaction'
local lunette = require '@lunette'
local panels = require '@lunette-contracts/panels'
local selection = require '@lunette-contracts/selection'
local vocabulary = require '@lunette-contracts/vocabulary'
local format = require '../private/format'
local properties = require '../private/properties'

local expect = testing.expect
local test = testing.suite()
local ENTRY = 'desktop/persistence'
local ENTRIES = { 'theme', 'frame', 'panels', 'tags', 'rules', 'drops', ENTRY }

local function window(session: testing.Session, id: number, x: number): (panels.WindowPanel, testing.Context)
  local observed = session:observe(panels.capability)
  return observed.service:fromWindow(observed.context, session.native.newWindow(id), {
    pose = lovr.math.newMat4():translate(x, 0, -2),
  }),
    observed.context
end

local function writes(session: testing.Session): number
  return session.native.events.fileWrites[properties.FILE] or 0
end

local function savedPositions(session: testing.Session): { [number]: number }
  local saved = format.read(assert(session.native.events.saved))
  assert(saved.kind == 'arrangement')
  local positions = {}
  for _, entry in saved.file.entries do
    positions[entry.slot] = (assert(vocabulary.decodePose(entry.pose)):getPosition())
  end
  return positions
end

test('drops share one arrangement write at the end of update', function()
  local session = testing.boot(ENTRIES)
  local first = window(session, 1, -1)
  local second = window(session, 2, 1)
  session:drop(first)
  local observed = session:observe(frame.capability)
  local update = observed.service:onUpdate(observed.context, {
    phase = 'overlay',
    run = function(): ()
      session:drop(second)
      second:setPose(lovr.math.newMat4():translate(3, 0, -2))
      expect.equal(writes(session), 0, 'the drop has not saved properties yet')
      expect.equal(session.native.events.writes, 0, 'overlay drops have not saved yet')
    end,
  })
  expect.equal(session.native.events.writes, 0, 'a drop does not write inline')
  session:update()
  update:dispose()

  expect.equal(writes(session), 1, 'one properties write')
  expect.equal(session.native.events.writes, 1, 'one arrangement write')
  local positions = savedPositions(session)
  expect.near(positions[1], -1, 1e-5, 'the first panel is saved')
  expect.near(positions[2], 3, 1e-5, 'the last overlay pose is saved')

  session:update()
  expect.equal(writes(session), 1, 'an idle update does not write properties')
  expect.equal(session.native.events.writes, 1, 'an idle update does not write the arrangement')
  session:close()
  expect.equal(writes(session), 1, 'a clean unload does not write properties')
  expect.equal(session.native.events.writes, 1, 'a clean unload does not write the arrangement')
end)

for _, pending in { false, true } do
  test(if pending then 'quit flushes pending changes once' else 'quit still saves without pending changes', function()
    local session = testing.boot(ENTRIES)
    local panel = window(session, 1, 2)
    if pending then
      session:drop(panel)
    end
    expect.equal(session:quit(), false, 'quit is not vetoed')
    expect.equal(writes(session), 1, 'quit saves properties once')
    expect.equal(session.native.events.writes, 1, 'quit saves the arrangement once')
    expect.near(savedPositions(session)[1], 2, 1e-5, 'quit saves the live pose')
    session:close()
  end)
end

test('a failed properties write leaves the arrangement untouched until the next save', function()
  local session = testing.boot(ENTRIES)
  local panel, owner = window(session, 1, 2)
  session:drop(panel)
  panel:destroy(owner)
  session.native.events.saveFailure = 'the fixture refuses the properties write'
  session:update()
  expect.equal(session.native.events.writes, 0, 'the arrangement write does not run first')
  local log = assert(session.native.events.logs[1])
  expect.truthy(log[1]:find('the fixture refuses the properties write', 1, true), log[1])
  expect.equal(session:quit(), false, 'quit retries the save')
  expect.equal(session.native.events.writes, 1, 'quit writes once')
  expect.near(savedPositions(session)[1], 2, 1e-5, 'the drop snapshot survives the failed write')
  session:close()
end)

test('an explicit save writes immediately and consumes the pending drop', function()
  local session = testing.boot(ENTRIES)
  local panel = window(session, 1, 2)
  session:drop(panel)
  local service = assert(session:observe(arrangement.capability).service)
  expect.truthy(service:save(), 'the explicit save succeeds')
  expect.equal(session.native.events.writes, 1, 'the explicit save writes immediately')
  session:update()
  expect.equal(session.native.events.writes, 1, 'the update does not repeat the save')
  session:close()
end)

test('a failed quit save reports an error without vetoing quit or saving again on unload', function()
  local session = testing.boot(ENTRIES)
  local panel = window(session, 1, 2)
  session:drop(panel)
  session.native.events.writeMode = 'refuse'
  expect.equal(session:quit(), false, 'a failed save does not veto quit')
  local reports = session.native.events.reported
  expect.equal(#reports, 1, 'one failure is reported')
  expect.truthy(reports[1].message:find('arrangement was not saved', 1, true), reports[1].message)
  expect.equal(session.native.events.writes, 1, 'only one arrangement write is attempted')
  session:close()
end)

test('unload flushes pending drops while revoked public methods remain inactive', function()
  local session = testing.boot(ENTRIES)
  local panel = window(session, 1, 2)
  local service = assert(session:observe(arrangement.capability).service)
  local save, restore = service.save, service.restore
  session:drop(panel)
  expect.equal(session.native.events.writes, 0, 'the drop is pending before unload')
  local entry = session.instances[ENTRY]
  entry:disable()
  expect.equal(entry:state(), 'inactive', 'the entry unloads normally')
  expect.equal(writes(session), 1, 'cleanup saves properties')
  expect.equal(session.native.events.writes, 1, 'cleanup saves the arrangement')
  expect.near(savedPositions(session)[1], 2, 1e-5, 'cleanup saves the live pose')
  local written, message = save(service)
  expect.falsy(written, 'a retained method cannot save after unload')
  expect.truthy(message and message:find('inactive', 1, true), 'the save reports inactivity')
  expect.equal(restore(service), 0, 'a retained method cannot restore after unload')
  session:drop(panel)
  session:update()
  expect.equal(session.native.events.writes, 1, 'the unloaded entry no longer handles drops')
  session:close()
end)

test('a dropped panel that closes before the flush keeps its committed pose', function()
  local session = testing.boot(ENTRIES)
  local panel, owner = window(session, 1, 0)
  panel:setPose(lovr.math.newMat4():translate(3, 0, -2))
  session:drop(panel)
  expect.truthy(panel:destroy(owner), 'the panel closes before update')
  session:update()
  expect.equal(session.native.events.writes, 1, 'the drop still saves once')
  expect.near(savedPositions(session)[1], 3, 1e-5, 'the closed panel keeps its drop pose')
  session:close()
end)

test('a group commit and each history replay save both panel poses in one batch', function()
  local native = testing.native()
  local seat = lunette.newSeat { name = 'persistence-group' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  local entries = table.clone(ENTRIES)
  for _, name in { 'surfaces', 'focus', 'interaction', 'history', 'selection' } do
    table.insert(entries, name)
  end
  local session = testing.boot(entries, { native = native })
  local first = window(session, 1, -1)
  local second = window(session, 2, 1)
  local interactionObserver = session:observe(interaction.capability)
  local service = assert(interactionObserver.service)
  local selected = assert(session:observe(selection.capability).service)
  local timeline = assert(session:observe(history.capability).service)
  local observedDrops = session:observe(drops.capability)
  local dropped: { drops.Surface } = {}
  observedDrops.service:onDropped(observedDrops.context, {
    run = function(drop: drops.Drop): ()
      table.insert(dropped, drop.surface)
    end,
  })
  expect.truthy(selected:replace { assert(service:targetFor(first)), assert(service:targetFor(second)) })
  local control = assert(service:begin(interactionObserver.context, { target = assert(selected:toolTarget()) }))
  control:propose { pose = lovr.math.newMat4():translate(3, 0, -2) }
  expect.equal(native.events.writes, 0, 'a group preview does not save')
  expect.truthy(control:commit(), 'the group commits')
  expect.equal(#dropped, 2, 'the group emits two drops')
  expect.truthy(table.find(dropped, first) and table.find(dropped, second), 'each member emits a drop')
  local view = timeline:view()
  expect.equal(#view.entries, 1, 'the group adds one history entry')
  expect.equal(#view.entries[1].changes, 2, 'the history entry holds both changes')

  local function flush(expectedWrites: number, x1: number, x2: number): ()
    expect.equal(native.events.writes, expectedWrites - 1, 'drops do not write inline')
    session:update()
    expect.equal(native.events.writes, expectedWrites, 'the drops share one arrangement write')
    expect.equal(writes(session), expectedWrites, 'the drops share one properties write')
    local positions = savedPositions(session)
    expect.near(positions[1], x1, 1e-5, 'the first member pose is saved')
    expect.near(positions[2], x2, 1e-5, 'the second member pose is saved')
  end
  flush(1, 2, 4)
  expect.equal(timeline:undo().kind, 'applied', 'one undo applies both changes')
  flush(2, -1, 1)
  expect.equal(timeline:redo().kind, 'applied', 'one redo applies both changes')
  flush(3, 2, 4)
  expect.equal(#timeline:view().entries, 1, 'replay adds no history entries')
  seat:destroy()
  session:close()
end)

return test
