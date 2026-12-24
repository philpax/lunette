-- Covers closed subjects, kinds without a handler or of another version, revalidation before apply, a restart of the
-- history plugin that keeps the history, a new factory that starts empty as a source reload does, and inspection.
local testing = require '@testing'
local expect = testing.expect
local adapter = require '@lunette-plugin/adapter'
local schema = require '@lunette-plugin/schema'
local history = require '@lunette-contracts/history'
local fixture = require './support/fixture'

local test = testing.suite()

local function reason(outcome: history.Outcome): string?
  return if outcome.kind == 'refused' then outcome.reason else nil
end

test("a closed subject's entries leave, and a check that finds the subject closed lets undo continue", function()
  local f = fixture.start()
  fixture.handle(f)
  fixture.set(f, 'kept', 1)
  fixture.set(f, 'closing', 1)
  fixture.set(f, 'kept', 2)
  fixture.set(f, 'closing', 2)
  f.service:undo()
  f.service:close(f.owner, 'closing')
  expect.equal(fixture.labels(f), 'set kept, set kept @2', 'the entries of the closed subject leave')
  expect.equal(f.service:undo().kind, 'applied', 'undo reaches the remaining entries')
  expect.equal(f.values.kept, 1)

  fixture.set(f, 'hidden', 1)
  f.modes.hidden = 'closed'
  local outcome = f.service:undo()
  expect.equal(if outcome.kind == 'applied' then outcome.label else nil, 'set kept', 'undo continues past it')
  expect.equal(fixture.labels(f), 'set kept @0', 'the subject the check found closed leaves')
  f.session:close()
end)

test('a kind is refused while no handler serves it, and while its handler applies another shape', function()
  local f = fixture.start()
  local handler = fixture.handle(f)
  fixture.set(f, 'a', 1)
  handler:dispose()
  expect.equal(
    reason(f.service:undo()),
    'nothing applies test/counter changes now',
    'an ended handler leaves its kind unavailable'
  )
  local view = f.service:view()
  expect.equal(#view.kinds, 1, 'inspection lists the kind of the entry')
  expect.falsy(view.kinds[1].available, 'as unavailable')

  local renamed = history.kind<<any>> {
    name = 'test/counter',
    version = 1,
    schema = schema.object { count = schema.number() },
  }
  local reshaped = f.service:handle(f.owner, renamed, {
    check = function(_application: history.Application<any>): history.Readiness
      return history.READY
    end,
    apply = function(_application: history.Application<any>): () end,
  })
  expect.truthy(
    string.find(reason(f.service:undo()) or '', 'no longer matches test/counter', 1, true),
    'values that no longer match the schema are refused before any check'
  )
  reshaped:dispose()

  local newer = history.kind<<any>> { name = 'test/counter', version = 2, schema = schema.object {} }
  local versioned = f.service:handle(f.owner, newer, {
    check = function(_application: history.Application<any>): history.Readiness
      return history.READY
    end,
    apply = function(_application: history.Application<any>): () end,
  })
  expect.equal(
    reason(f.service:undo()),
    'the change is version 1 of test/counter, and its handler applies version 2',
    'an entry of another version is refused'
  )
  expect.falsy(pcall(fixture.handle, f), 'a second handler for a served kind raises')
  versioned:dispose()

  fixture.handle(f)
  expect.equal(f.service:undo().kind, 'applied', 'the entry applies once its handler registers again')
  f.session:close()
end)

test('the history survives a restart of its plugin, and a new factory starts empty', function()
  local f = fixture.start()
  local producer = f.session:use(adapter.define {
    name = 'producer',
    requires = { history.capability },
    init = function(context: adapter.Context)
      fixture.handle(f, context, context:require(history.capability))
    end,
  })
  fixture.set(f, 'a', 1)
  fixture.set(f, 'a', 2)
  f.service:undo()
  f.session.instances.history:disable()
  f.session.runtime:drain()
  f.session.instances.history:enable()
  f.session.runtime:drain()
  expect.equal(producer:state(), 'active', 'the producer starts again with the history')
  fixture.refresh(f)
  expect.equal(fixture.labels(f), 'set a, set a @1', 'the entries and the position survive the restart')
  expect.equal(f.service:redo().kind, 'applied', 'and apply through the producer that registered again')
  expect.equal(f.values.a, 2)
  f.session:close()

  -- A source reload makes the factory again, as a new runtime does.
  local fresh = fixture.start()
  expect.equal(fixture.labels(fresh), ' @0', 'the new factory holds no entry')
  fresh.session:close()
end)

test('inspection reports the entries, the position, and the kinds, and invokes no handler', function()
  local f = fixture.start()
  fixture.handle(f)
  fixture.set(f, 'a', 1)
  fixture.set(f, 'b', 2)
  f.service:undo()
  table.clear(f.calls)
  local view = f.service:view()
  expect.equal(#view.entries, 2)
  expect.equal(view.position, 1)
  expect.equal(view.entries[2].changes[1].subject, 'b', 'each change names its subject')
  expect.equal(view.entries[2].changes[1].kind, 'test/counter', 'its kind')
  expect.equal(view.entries[2].changes[1].version, 1, 'and its version')
  expect.equal((view.entries[2].changes[1].after :: any).value, 2, 'with its values')
  expect.truthy(view.kinds[1].available, 'the served kind is available')
  local snapshot = f.service:inspect()
  expect.equal(snapshot.state.entries, 2)
  expect.equal(snapshot.state.position, 1)
  expect.equal(#f.calls, 0, 'no handler ran')
  f.session:close()
end)

return test
