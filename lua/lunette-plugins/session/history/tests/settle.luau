-- Covers the settle hook: it runs before an undo or a redo picks its entry, the records it makes are recorded normally,
-- an error in it is reported without stopping the undo, a handler whose owner ended does not settle, a request made
-- while settling is refused, and the field is validated.
local testing = require '@testing'
local expect = testing.expect
local adapter = require '@lunette-plugin/adapter'
local schema = require '@lunette-plugin/schema'
local history = require '@lunette-contracts/history'
local fixture = require './support/fixture'

local test = testing.suite()

local function calls(f: fixture.Fixture): string
  return table.concat(f.calls, '; ')
end

-- Registers a handler of a kind of its own, whose settle is the given function.
local function handleOther(f: fixture.Fixture, name: string, settle: () -> ()): testing.Effect
  local kind = history.kind<<any>> { name = name, version = 1, schema = schema.object {} }
  return f.service:handle(f.owner, kind, {
    check = function(_application: history.Application<any>): history.Readiness
      return history.READY
    end,
    apply = function(_application: history.Application<any>): () end,
    settle = settle,
  })
end

test('settle runs once before an undo or a redo picks its entry, even when the history is empty', function()
  local f = fixture.start()
  fixture.handle(f, nil, nil, function(): () end)
  expect.equal(f.service:undo().kind, 'empty', 'an empty history has nothing to undo')
  expect.equal(calls(f), 'settle', 'and still settles')
  expect.equal(f.service:redo().kind, 'empty', 'nothing to redo')
  expect.equal(calls(f), 'settle; settle', 'a redo settles as well')

  fixture.set(f, 'a', 1)
  table.clear(f.calls)
  expect.equal(f.service:undo().kind, 'applied')
  expect.equal(calls(f), 'settle; check a; apply a 0', 'the undo settles before it checks the entry')
  table.clear(f.calls)
  expect.equal(f.service:redo().kind, 'applied')
  expect.equal(calls(f), 'settle; check a; apply a 1', 'the redo settles before it checks the entry')
  f.session:close()
end)

test('a record made while settling is recorded and becomes the entry that undo applies', function()
  local f = fixture.start()
  local pending: (() -> ())? = nil
  fixture.handle(f, nil, nil, function(): ()
    local run = pending
    pending = nil
    if run then
      run()
    end
  end)
  fixture.set(f, 'a', 1)
  local recorded: { history.Recorded } = {}
  pending = function(): ()
    table.insert(recorded, fixture.set(f, 'b', 5))
  end
  local outcome = f.service:undo()
  expect.equal(recorded[1], 'recorded', 'the record is not suppressed')
  expect.equal(if outcome.kind == 'applied' then outcome.label else nil, 'set b', 'the settled entry is the one undone')
  expect.equal(f.values.b, 0, 'its subject takes the before value')
  expect.equal(f.values.a, 1, 'and the earlier entry stays')
  expect.equal(fixture.labels(f), 'set a, set b @1')

  pending = function(): ()
    table.insert(recorded, fixture.set(f, 'c', 7))
  end
  expect.equal(f.service:redo().kind, 'empty', 'a record made while settling discards the entries to redo')
  expect.equal(recorded[2], 'recorded')
  expect.equal(fixture.labels(f), 'set a, set c @2')
  f.session:close()
end)

test('a settle that raises is reported, and the undo and the later settles proceed', function()
  local f = fixture.start()
  local later = false
  fixture.handle(f, nil, nil, function(): ()
    error('settle failed', 0)
  end)
  handleOther(f, 'test/later', function(): ()
    later = true
  end)
  fixture.set(f, 'a', 1)
  expect.equal(f.service:undo().kind, 'applied', 'the undo proceeds')
  expect.equal(f.values.a, 0)
  expect.truthy(later, 'the settle after it runs')
  local reports = fixture.reports(f)
  expect.equal(#reports, 1, 'the error is reported')
  expect.truthy(string.find(reports[1], 'settle failed', 1, true), 'with its message')
  f.session:close()
end)

test('settles run in registration order, and a settle that ends a later handler keeps it from settling', function()
  local f = fixture.start()
  local order: { string } = {}
  local second: testing.Effect? = nil
  handleOther(f, 'test/zeta', function(): ()
    table.insert(order, 'zeta')
  end)
  fixture.handle(f, nil, nil, function(): ()
    table.insert(order, 'counter')
  end)
  second = handleOther(f, 'test/alpha', function(): ()
    table.insert(order, 'alpha')
  end)
  f.service:undo()
  expect.equal(table.concat(order, ' '), 'zeta counter alpha', 'the handlers settle as they registered')

  table.clear(order)
  local ended = second
  expect.truthy(ended, 'the last handler registered')
  if ended then
    ended:dispose()
  end
  handleOther(f, 'test/omega', function(): ()
    table.insert(order, 'omega')
  end)
  f.service:redo()
  expect.equal(table.concat(order, ' '), 'zeta counter omega', 'a disposed handler no longer settles')

  table.clear(order)
  local victim: testing.Effect? = nil
  local ender = handleOther(f, 'test/ender', function(): ()
    if victim then
      victim:dispose()
    end
  end)
  victim = handleOther(f, 'test/victim', function(): ()
    table.insert(order, 'victim')
  end)
  f.service:redo()
  expect.equal(table.concat(order, ' '), 'zeta counter omega', 'the handler that a settle ended does not settle')
  ender:dispose()
  f.session:close()
end)

test('a handler whose owner ended does not settle', function()
  local f = fixture.start()
  local producer = f.session:use(adapter.define {
    name = 'producer',
    requires = { history.capability },
    init = function(context: adapter.Context)
      fixture.handle(f, context, context:require(history.capability), function(): () end)
    end,
  })
  fixture.set(f, 'a', 1)
  table.clear(f.calls)
  f.service:undo()
  expect.equal(calls(f), 'settle; check a; apply a 0', 'the live producer settles')

  producer:disable()
  f.session.runtime:drain()
  table.clear(f.calls)
  expect.equal(f.service:redo().kind, 'refused', 'the stopped producer applies nothing')
  expect.equal(#f.calls, 0, 'and does not settle')

  local handler = fixture.handle(f, nil, nil, function(): () end)
  handler:dispose()
  table.clear(f.calls)
  f.service:redo()
  expect.equal(#f.calls, 0, 'a disposed handler does not settle')
  f.session:close()
end)

test('an undo or a redo requested while settling is refused and the outer request proceeds', function()
  local f = fixture.start()
  local nested: { history.Outcome } = {}
  fixture.handle(f, nil, nil, function(): ()
    table.insert(nested, f.service:undo())
    table.insert(nested, f.service:redo())
  end)
  fixture.set(f, 'a', 1)
  table.clear(f.calls)
  expect.equal(f.service:undo().kind, 'applied', 'the outer undo applies')
  expect.equal(calls(f), 'settle; check a; apply a 0', 'the nested requests apply nothing')
  expect.equal(#nested, 2)
  for _, outcome in nested do
    expect.equal(outcome.kind, 'refused', 'a nested request is refused')
    expect.equal(
      if outcome.kind == 'refused' then outcome.reason else nil,
      'another undo or redo is applying',
      'as one in progress'
    )
  end
  expect.equal(fixture.labels(f), 'set a @0')
  f.session:close()
end)

test('the settle field is a function, and the other handler fields stay closed', function()
  local f = fixture.start()
  local function register(handler: any): testing.Effect
    return f.service:handle(f.owner, fixture.KIND, handler)
  end
  local function check(_application: history.Application<any>): history.Readiness
    return history.READY
  end
  local function apply(_application: history.Application<any>): () end

  local ok, problem = pcall(register, { check = check, apply = apply, settle = 'later' })
  expect.falsy(ok, 'a string is not a settle')
  expect.truthy(string.find(tostring(problem), 'settle is a function, not a string', 1, true), 'the error says so')
  expect.falsy(pcall(register, { check = check, apply = apply, settle = false }), 'neither is false')
  expect.falsy(pcall(register, { check = check, apply = apply, commit = apply }), 'an unknown field is rejected')

  local registered, effect = pcall(register, { check = check, apply = apply, settle = apply })
  expect.truthy(registered, 'a function is accepted, and the rejected handlers left nothing registered')
  if registered then
    (effect :: testing.Effect):dispose()
  end
  registered, effect = pcall(register, { check = check, apply = apply })
  expect.truthy(registered, 'a handler without a settle is accepted')
  f.session:close()
end)

return test
