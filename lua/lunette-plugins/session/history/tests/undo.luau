-- Covers undo and redo through handlers: applying before and after values, discarding redo, refusal that stops undo,
-- handler errors that become refusals, groups that apply whole or not at all, and no recording while an entry applies.
local testing = require '@testing'
local expect = testing.expect
local history = require '@lunette-contracts/history'
local fixture = require './support/fixture'

local test = testing.suite()

test('undo applies the before values and redo the after values, and a new record discards redo', function()
  local f = fixture.start()
  fixture.handle(f)
  expect.equal(f.service:undo().kind, 'empty', 'an empty history has nothing to undo')
  expect.equal(fixture.set(f, 'a', 1), 'recorded')
  fixture.set(f, 'a', 2)
  fixture.set(f, 'b', 5)
  local outcome = f.service:undo()
  expect.equal(outcome.kind, 'applied', 'the undo applies')
  expect.equal(if outcome.kind == 'applied' then outcome.label else nil, 'set b', 'and names its entry')
  expect.equal(f.values.b, 0, 'the subject takes its before value')
  f.service:undo()
  expect.equal(f.values.a, 1, 'a second undo reverts the entry before')
  expect.equal(fixture.labels(f), 'set a, set a, set b @1', 'the position moves back')
  expect.equal(f.service:redo().kind, 'applied')
  expect.equal(f.values.a, 2, 'redo applies the after value')
  fixture.set(f, 'c', 7)
  expect.equal(fixture.labels(f), 'set a, set a, set c @3', 'the record discards the undone entry')
  expect.equal(f.service:redo().kind, 'empty', 'nothing is left to redo')
  f.session:close()
end)

test('a refused entry stops undo with its reason until the reason no longer applies', function()
  local f = fixture.start()
  fixture.handle(f)
  fixture.set(f, 'a', 1)
  fixture.set(f, 'b', 2)
  f.modes.b = 'refuse'
  local outcome = f.service:undo()
  expect.equal(outcome.kind, 'refused', 'the refusal stops undo')
  expect.equal(if outcome.kind == 'refused' then outcome.reason else nil, 'b is busy', 'with the reason')
  expect.equal(fixture.labels(f), 'set a, set b @2', 'the position does not move')
  expect.equal(f.values.a, 1, 'and the entry before is not applied')
  local logged = f.native.events.logs[#f.native.events.logs]
  expect.equal(logged and logged[1], 'Cannot undo set b: b is busy', 'the refusal is reported')

  f.values.b = 3
  f.modes.b = nil
  outcome = f.service:undo()
  expect.equal(if outcome.kind == 'refused' then outcome.reason else nil, 'b changed since', 'a changed value refuses')
  f.values.b = 2
  expect.equal(f.service:undo().kind, 'applied', 'undo continues once the reason no longer applies')
  expect.equal(f.values.b, 0)
  f.session:close()
end)

test('an error in check or apply becomes a refusal with the error as its reason and is reported', function()
  local f = fixture.start()
  fixture.handle(f)
  fixture.set(f, 'a', 1)
  f.modes.a = 'raise-check'
  local outcome = f.service:undo()
  expect.equal(if outcome.kind == 'refused' then outcome.reason else nil, 'a check failed', 'the check error')
  local reports = fixture.reports(f)
  expect.equal(#reports, 1, 'the error is reported')
  expect.truthy(string.find(reports[1], 'a check failed', 1, true), 'with its message')
  f.modes.a = 'raise-apply'
  outcome = f.service:undo()
  expect.equal(if outcome.kind == 'refused' then outcome.reason else nil, 'a apply failed', 'the apply error')
  expect.equal(#fixture.reports(f), 1, 'is reported')
  expect.equal(fixture.labels(f), 'set a @1', 'the position does not move')
  f.session:close()
end)

test('a group applies only when every change is ready, and an apply failure reverts what applied', function()
  local f = fixture.start()
  fixture.handle(f)
  local changes = { fixture.change(f, 'a', 1), fixture.change(f, 'b', 2), fixture.change(f, 'c', 3) }
  expect.equal(f.service:record(f.owner, { label = 'arrange', changes = changes }), 'recorded')
  f.modes.c = 'refuse'
  table.clear(f.calls)
  expect.equal(f.service:undo().kind, 'refused', 'one refused change refuses the group')
  expect.equal(table.concat(f.calls, '; '), 'check a; check b; check c', 'every change is checked, and none applies')

  f.modes.c = nil
  f.modes.b = 'raise-apply'
  table.clear(f.calls)
  expect.equal(f.service:undo().kind, 'refused', 'a failed apply refuses the group')
  expect.equal(
    table.concat(f.calls, '; '),
    'check a; check b; check c; apply a 0; apply b 0; apply a 1',
    'the change that applied is reverted'
  )
  expect.equal(f.values.a, 1, 'so the group is not left half applied')
  fixture.reports(f)

  f.modes.b = nil
  expect.equal(f.service:undo().kind, 'applied', 'a ready group applies')
  expect.equal(f.values.a + f.values.b + f.values.c, 0, 'every change reverts together')
  f.session:close()
end)

test('nothing is recorded while an undo or a redo applies', function()
  local f = fixture.start()
  fixture.handle(f)
  fixture.set(f, 'a', 1)
  f.recordDuringApply = true
  f.service:undo()
  f.service:redo()
  expect.equal(table.concat(f.nested, ' '), 'suppressed suppressed', 'the records made by apply are suppressed')
  expect.equal(fixture.labels(f), 'set a @1', 'the history holds only the original entry')
  f.session:close()
end)

test('the readiness constructors refuse an empty reason', function()
  expect.equal(history.refused('why').kind, 'refused')
  expect.falsy(pcall(history.refused, ''), 'an empty reason')
end)

return test
