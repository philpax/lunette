local testing = require '@testing'
local lunette = require '@lunette'
local readiness = require '../private/readiness'
local expect = testing.expect
local test = testing.suite()

local function instance(id: string, name: string, state: lunette.PluginState, diagnostic: string?): any
  return { id = id, name = name, state = state, diagnostic = diagnostic }
end

local function snapshot(instances: { any }): lunette.PluginRuntimeSnapshot
  return { instances = instances, draining = false, closing = false, closed = false }
end

test('a runtime whose other instances are all active has no problems', function()
  local problems = readiness.problems(
    snapshot {
      instance('1', 'bindings', 'active'),
      instance('2', 'laser/bindings', 'active'),
      instance('3', 'dev/bindings-reference', 'loading'),
    },
    '3'
  )
  expect.equal(#problems, 0, 'the generator itself is still loading')
end)

test('each instance that is not active is named with its state and diagnostic', function()
  local problems = readiness.problems(
    snapshot {
      instance('1', 'panels', 'failed', 'plugin load: panels: attempt to index nil'),
      instance('2', 'desktop/actions/panels', 'inactive'),
      instance('3', 'laser', 'active'),
      instance('4', 'dev/bindings-reference', 'loading'),
    },
    '4'
  )
  expect.equal(
    table.concat(problems, '\n'),
    'panels (instance 1) is failed: plugin load: panels: attempt to index nil\n'
      .. 'desktop/actions/panels (instance 2) is inactive',
    'a failed plugin and a child waiting for its provider'
  )
end)

test('without an own instance, every instance that is not active is a problem', function()
  local problems = readiness.problems(snapshot { instance('1', 'dev/bindings-reference', 'loading') }, nil)
  expect.equal(#problems, 1, 'nothing is excused')
end)

return test
