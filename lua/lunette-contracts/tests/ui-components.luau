-- Covers lua/lunette-contracts/ui-components.luau: the props schema of the Settings sections outlet, which takes the
-- surface that the popup edits and nothing else.

local testing = require '@testing'
local expect = testing.expect
local uiComponents = require '@lunette-contracts/ui-components'

local test = testing.suite()

test("a Settings section's props hold a surface and nothing else", function()
  local schema = uiComponents.settingsSections.props
  local surface = { dead = false }
  local parsed = schema.parse { surface = surface }
  expect.equal(parsed.surface, surface :: any, 'the surface passes as it is')
  expect.raises(function()
    schema.parse { surface = 'panel' }
  end, 'edits a surface, not a string')
  expect.raises(function()
    schema.parse { surface = surface, title = 'Transform' }
  end, 'takes no prop title')
  expect.raises(function()
    schema.parse(nil)
  end, 'is a table, not a nil')
end)

return test
