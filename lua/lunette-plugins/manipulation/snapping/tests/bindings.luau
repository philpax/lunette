-- Covers the bindings that snapping registers: both are accepted in the manipulation context, and the controller
-- increment binding, a hold of the upper face button, neither conflicts with nor shadows the hide panels binding, a
-- double-tap of the left upper face button, because a hold and a double-tap are different gestures.
local testing = require '@testing'
local bindings = require '@lunette-contracts/bindings'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

test('the snapping bindings are accepted, and the increment hold does not shadow the hide panels double-tap', function()
  local f = fixture { entries = { 'bindings' } }
  local observed = f.session:observe(bindings.capability)
  local service, owner = assert(observed.service), assert(observed.context)
  local hide = service:register(owner, {
    name = 'hide-panels',
    description = 'Hides every panel, or shows them again.',
    context = 'always',
    controllers = {
      inputs = {
        { kind = 'controller', controls = { 'upper-face' }, hands = { 'left' }, gestures = { 'double-tap' } },
      },
    },
  })
  local seen: { [string]: bindings.Listed } = {}
  for _, listed in service:list().bindings do
    seen[listed.id] = listed
  end
  for _, name in { 'increment', 'suspend' } do
    local listed = assert(seen['desktop/snapping.' .. name], name .. ' is registered')
    expect.equal(listed.refused, nil, name .. ' is accepted')
    expect.equal(listed.context, 'session', name .. ' applies during a manipulation')
  end
  expect.truthy(hide:accepted(), 'the hide panels double-tap is accepted beside the increment hold')
  local session = service:enter(owner, 'session')
  expect.truthy(hide:applies 'controllers', 'during a manipulation the increment hold does not shadow it')
  session:dispose()
  f:close()
end)

return test
