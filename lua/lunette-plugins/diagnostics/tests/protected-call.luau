-- Covers protected calls: the values that a call passes on, and what a failure reports.
local testing = require '@testing'
local protected = require '../protected-call'
local expect = testing.expect
local test = testing.suite()

test('a call passes its values on, and a failure reports the message and where it was raised', function()
  local native = testing.native()
  local received: { any } = {}
  local function run(...: any): ()
    received = { ... }
  end
  expect.truthy(protected.call('a context', run, 1, nil, 'three'), 'the call returns')
  expect.equal(`{received[1]} {received[2]} {received[3]}`, '1 nil three', 'every value, nil included')
  expect.equal(#native.events.reported, 0, 'and reports nothing')
  local function fail(value: string): ()
    error('raised with ' .. value, 0)
  end
  local ok, message = protected.attempt('a context', fail, 'a value')
  expect.falsy(ok, 'the call fails')
  expect.equal(message, 'raised with a value', 'and answers the message')
  local report = native.events.reported[1]
  expect.equal(report.message, 'a context: raised with a value', 'the report')
  expect.truthy(string.find(report.traceback, 'protected%-call'), 'the traceback names the function that raised')
end)

test('a raised value without a description is still reported', function()
  local native = testing.native()
  local silent = setmetatable({}, {
    __tostring = function(): string
      error 'no description'
    end,
  })
  local ok = protected.call('a context', function(): ()
    error(silent, 0)
  end)
  expect.falsy(ok, 'the call fails')
  expect.equal(native.events.reported[1].message, 'a context: the callback raised nothing describable', 'the report')
end)

return test
