-- Covers the bindings that snapping registers: both are accepted in the manipulation context, and the controller
-- increment binding, a hold of the upper face button, does not conflict with the hide panels binding, a double-tap of
-- the left upper face button, because conflicts compare gestures. It shadows that binding while a session that
-- controllers drive is live, because shadowing does not compare gestures.
local testing = require '@testing'
local bindings = require '@lunette-contracts/bindings'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

test(
  'the snapping bindings are accepted, and the increment hold shadows the hide panels double-tap in a session',
  function()
    local f = fixture { entries = { 'bindings' } }
    local observed = f.session:observe(bindings.capability)
    local service, owner = assert(observed.service), assert(observed.context)
    local hide = service:register(owner, {
      name = 'hide-panels',
      title = 'Test',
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
    local mouse = service:enter(owner, 'session', { 'keyboardMouse' })
    expect.truthy(hide:applies 'controllers', 'a session that the mouse drives leaves the controllers alone')
    mouse:dispose()
    local session = service:enter(owner, 'session', { 'controllers' })
    expect.falsy(hide:applies 'controllers', 'during a controller manipulation the increment hold shadows it')
    session:dispose()
    expect.truthy(hide:applies 'controllers', 'the double-tap applies again once the session ends')
    f:close()
  end
)

return test
