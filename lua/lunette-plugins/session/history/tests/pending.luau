-- Covers the pending check: it is asked after the settles and before an entry is chosen, its reason refuses an undo or
-- a redo whichever producer's entry is next, an error or a malformed answer refuses with a reason, a handler whose
-- registration ended is not asked, and the field is validated.
local testing = require '@testing'
local expect = testing.expect
local schema = require '@lunette-plugin/schema'
local history = require '@lunette-contracts/history'
local fixture = require './support/fixture'

local test = testing.suite()

-- Registers a handler of a kind of its own whose pending check is the given function, and logs each question.
local function holding(f: fixture.Fixture, owner: testing.Context, pending: () -> string?): testing.Effect
  local kind = history.kind<<any>> { name = 'test/waiting', version = 1, schema = schema.object {} }
  return f.service:handle(owner, kind, {
    check = function(_application: history.Application<any>): history.Readiness
      return history.READY
    end,
    apply = function(_application: history.Application<any>): () end,
    pending = function(): string?
      table.insert(f.calls, 'pending')
      return pending()
    end,
  })
end

local function reason(outcome: history.Outcome): string?
  return if outcome.kind == 'refused' then outcome.reason else nil
end

test("a pending change of one producer holds every producer's entries", function()
  local f = fixture.start()
  fixture.handle(f, nil, nil, function(): () end)
  local waiting: string? = 'a resize is waiting'
  holding(f, f.owner, function(): string?
    return waiting
  end)
  fixture.set(f, 'a', 1)
  local outcome = f.service:undo()
  expect.equal(reason(outcome), 'a resize is waiting', 'the counter entry is held by the other producer')
  expect.equal(if outcome.kind == 'refused' then outcome.label else nil, 'set a', 'with the label of the entry next')
  expect.equal(table.concat(f.calls, '; '), 'settle; pending', 'asked after the settles, before any check')
  expect.equal(f.values.a, 1, 'nothing applied')
  expect.equal(reason(f.service:redo()), 'a resize is waiting', 'a redo is held as well, even with nothing to redo')
  waiting = nil
  expect.equal(f.service:undo().kind, 'applied', 'the undo applies once nothing is pending')
  f.session:close()
end)

test('an error or a malformed answer refuses, and an ended registration is not asked', function()
  local f = fixture.start()
  fixture.handle(f)
  fixture.set(f, 'a', 1)
  local answer: () -> string? = function(): string?
    error('pending failed', 0)
  end
  local effect = holding(f, f.owner, function(): string?
    return answer()
  end)
  expect.equal(reason(f.service:undo()), 'pending failed', 'an error is the reason')
  expect.truthy(#fixture.reports(f) > 0, 'and is reported')
  answer = function(): string?
    return ''
  end
  expect.truthy(
    string.find(reason(f.service:undo()) or '', 'answers a reason or nil', 1, true),
    'an empty reason is refused as malformed'
  )
  effect:dispose()
  table.clear(f.calls)
  expect.equal(f.service:undo().kind, 'applied', 'a handler whose registration ended holds nothing')
  expect.equal(table.find(f.calls, 'pending'), nil, 'and is not asked')
  f.session:close()
end)

test('a pending check that is not a function is refused at registration', function()
  local f = fixture.start()
  local kind = history.kind<<any>> { name = 'test/bad', version = 1, schema = schema.object {} }
  expect.raises(function()
    f.service:handle(f.owner, kind, {
      check = function(_application: history.Application<any>): history.Readiness
        return history.READY
      end,
      apply = function(_application: history.Application<any>): () end,
      pending = 'soon' :: any,
    })
  end, 'pending check is a function', 'a string pending check')
  f.session:close()
end)

return test
