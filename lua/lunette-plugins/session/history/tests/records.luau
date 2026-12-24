-- Covers recording: kinds admit only plain-data schemas, a record must hold plain data that matches its kind's schema,
-- the history stays within its capacity, and a coalescing key merges records within the merge interval.
local testing = require '@testing'
local expect = testing.expect
local schema = require '@lunette-plugin/schema'
local history = require '@lunette-contracts/history'
local fixture = require './support/fixture'

local test = testing.suite()

local function raises(run: () -> (), wanted: string, what: string): ()
  local ok, problem = pcall(run)
  expect.falsy(ok, what)
  expect.truthy(string.find(tostring(problem), wanted, 1, true), what .. ': ' .. tostring(problem))
end

test('a kind declares a name, a whole version, and a schema of plain data', function()
  local values = schema.object { value = schema.number() }
  raises(function()
    history.kind<<any>> { name = '', version = 1, schema = values }
  end, 'has a name', 'an empty name')
  raises(function()
    history.kind<<any>> { name = 'test/kind', version = 1.5, schema = values }
  end, 'positive whole version', 'a fractional version')
  raises(function()
    history.kind<<any>> { name = 'test/kind', version = 1, schema = { parse = print } :: any }
  end, 'schema descriptor', 'a forged schema')
  raises(function()
    history.kind<<any>> {
      name = 'test/kind',
      version = 1,
      schema = schema.object { run = schema.optional(schema.callback(print)) },
    }
  end, 'not plain data', 'a callback schema')
  raises(function()
    local spec: any = { name = 'test/kind', version = 1, schema = values, extra = true }
    history.kind<<any>>(spec)
  end, 'not a kind field', 'an unknown field')
end)

test('a record holds plain data that matches its kind, and is refused otherwise', function()
  local f = fixture.start()
  local function record(before: unknown, after: unknown): () -> ()
    return function(): ()
      f.service:record(f.owner, {
        label = 'set',
        changes = { history.change(fixture.KIND, { subject = 'a', before = before :: any, after = after :: any }) },
      })
    end
  end
  raises(record({ value = print }, { value = 1 }), 'is a function', 'a function')
  raises(record({ value = lovr.math.newMat4() }, { value = 1 }), 'not plain data', 'userdata')
  raises(record(setmetatable({ value = 1 }, {}), { value = 1 }), 'has a metatable', 'a metatable')
  local cycle: { [string]: unknown } = { value = 1 }
  cycle.self = cycle
  raises(record({ value = 1 }, cycle), 'contains itself', 'a cycle')
  raises(record({ value = 'one' }, { value = 1 }), 'do not match', 'a value of the wrong type')
  raises(record({ value = 1, extra = 2 }, { value = 1 }), 'do not match', 'an undeclared field')
  raises(function()
    f.service:record(f.owner, { label = '', changes = { fixture.change(f, 'a', 1) } })
  end, 'has a label', 'an empty label')
  raises(function()
    f.service:record(f.owner, { label = 'none', changes = {} })
  end, 'at least one change', 'no change')
  raises(function()
    f.service:record(f.owner, { label = 'twice', changes = { fixture.change(f, 'a', 1), fixture.change(f, 'a', 2) } })
  end, 'once', 'one subject twice')
  expect.equal(fixture.labels(f), ' @0', 'no refused record joins the history')

  -- The stored values are the schema's frozen copy, so the producer's later changes to its tables do not reach them.
  local before = { value = 1 }
  f.service:record(f.owner, {
    label = 'copied',
    changes = { history.change(fixture.KIND, { subject = 'a', before = before, after = { value = 2 } }) },
  })
  before.value = 9
  expect.equal((f.service:view().entries[1].changes[1].before :: any).value, 1, 'the entry keeps its own copy')
  f.session:close()
end)

test('the history keeps its capacity, and a coalescing key merges records within the merge interval', function()
  local f = fixture.start { config = { capacity = 2, mergeInterval = 0.5 } }
  fixture.handle(f)
  f.native.events.time = 10
  fixture.set(f, 'a', 1)
  fixture.set(f, 'a', 2)
  fixture.set(f, 'a', 3)
  expect.equal(#f.service:view().entries, 2, 'the oldest entry leaves the full history')

  expect.equal(fixture.set(f, 'b', 1, 'nudge'), 'recorded')
  f.native.events.time = 10.4
  expect.equal(fixture.set(f, 'b', 2, 'nudge'), 'merged', 'a record with the key within the merge interval merges')
  f.native.events.time = 11
  expect.equal(fixture.set(f, 'b', 3, 'nudge'), 'recorded', 'a record after the merge interval does not')
  f.service:undo()
  expect.equal(f.values.b, 2, 'undo reverts the last entry')
  f.service:undo()
  expect.equal(f.values.b, 0, 'and the merged entry reverts to its first before value')
  f.session:close()
end)

return test
