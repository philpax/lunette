-- Covers the settled callback that apply receives: it replaces the side of the change that an undo or a redo took, the
-- entry then expects those values in the other direction, it stays valid after apply returns, it validates the values,
-- and it does nothing once the change has left the history.
local testing = require '@testing'
local expect = testing.expect
local history = require '@lunette-contracts/history'
local fixture = require './support/fixture'

local test = testing.suite()

type Values = fixture.Values

-- Registers a counter handler whose subjects settle one above the value applied, as a client that rounds its size
-- answers with another size than the one asked of it, and keeps each application's callback.
local function rounding(f: fixture.Fixture, kept: { history.Settled<Values> }): testing.Effect
  return f.service:handle(f.owner, fixture.KIND, {
    check = function(application: history.Application<Values>): history.Readiness
      if f.values[application.subject] ~= application.from.value then
        return history.refused 'changed since'
      end
      return history.READY
    end,
    apply = function(application: history.Application<Values>, settled: history.Settled<Values>): ()
      f.values[application.subject] = application.to.value + 1
      table.insert(kept, settled)
    end,
  })
end

local function change(f: fixture.Fixture): (number, number)
  local values = f.service:view().entries[1].changes[1]
  return (values.before :: Values).value, (values.after :: Values).value
end

test('the settled values replace the side an undo or a redo took, so the chain continues', function()
  local f = fixture.start()
  local kept: { history.Settled<Values> } = {}
  rounding(f, kept)
  fixture.set(f, 'a', 10)
  expect.equal(f.service:undo().kind, 'applied')
  expect.equal(f.values.a, 1, 'the subject settled one above the before value')
  expect.equal(f.service:redo().kind, 'refused', 'the entry still expects the before value')
  kept[1] { value = f.values.a }
  local before, after = change(f)
  expect.equal(before, 1, 'the undo took the settled before value')
  expect.equal(after, 10, 'the after value stays')
  expect.equal(f.service:redo().kind, 'applied', 'the redo applies from the settled value')
  kept[2] { value = f.values.a }
  before, after = change(f)
  expect.equal(after, 11, 'the redo took the settled after value')
  expect.equal(f.service:undo().kind, 'applied', 'and the undo applies again')
  f.session:close()
end)

test('settled values are validated, and a change that has left the history takes nothing', function()
  local f = fixture.start()
  local kept: { history.Settled<Values> } = {}
  rounding(f, kept)
  fixture.set(f, 'a', 10)
  f.service:undo()
  expect.raises(function()
    kept[1]({ value = 'eleven' } :: any)
  end, 'do not match', 'values that do not match the schema')
  expect.raises(function()
    kept[1]({ value = function(): () end } :: any)
  end, 'not plain data', 'values that are not plain data')
  fixture.set(f, 'b', 3)
  expect.equal(fixture.labels(f), 'set b @1', 'the new record discarded the undone entry')
  kept[1] { value = 99 }
  expect.equal(fixture.labels(f), 'set b @1', 'the callback of a discarded change changes nothing')
  local before = change(f)
  expect.equal(before, 0, 'the remaining entry keeps its values')
  f.session:close()
end)

return test
