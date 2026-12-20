-- Covers controller traversal: a hand moves focus and dismisses only while its ray points at no surface and no ray
-- drives a session, so the thumbstick and the face buttons serve a grab or a pointing ray rather than focus.
local testing = require '@testing'
local fixture = require '@testing/ui-host'
local interaction = require '@lunette-contracts/interaction'
local laser = require '@lunette-contracts/laser'
local expect = testing.expect
local test = testing.suite()

local function deflect(state: fixture.State, hand: 'left' | 'right'): ()
  state.fixture:axis(hand, 0, -1)
  state.fixture:step()
  state.fixture:axis(hand, 0, 0)
  state.fixture:step()
end

local function press(state: fixture.State, hand: 'left' | 'right', button: string): ()
  state.fixture:button(hand, button, true)
  state.fixture:step()
  state.fixture:button(hand, button, false)
  state.fixture:step()
end

test('a hand traverses only while its ray points at no surface and no ray drives a session', function()
  local state = fixture.boot { width = 0.3, height = 0.3, standard = true }
  local c = assert(state.components)
  fixture.show(
    state,
    c.Panel {
      c.Body {
        key = 'body',
        c.Button { key = 'one', label = 'One' },
        c.Button { key = 'two', label = 'Two' },
        c.Button { key = 'three', label = 'Three' },
      },
    }
  )
  local controls = state.fixture
  local session = assert(controls.session)
  controls:pose('left', lovr.math.newMat4():translate(-5, 0, 0):rotate(math.pi / 2, 0, 1, 0))
  controls:pose('right', lovr.math.newMat4():translate(5, 0, 0):rotate(-math.pi / 2, 0, 1, 0))
  controls:tracked('left', true)
  controls:tracked('right', true)
  controls:step()
  expect.truthy(state.service:nextPanel(), 'the panel takes session focus')
  local one, two, three =
    assert(state.panel:find 'body/one/face'),
    assert(state.panel:find 'body/two/face'),
    assert(state.panel:find 'body/three/face')
  expect.truthy(one.state.focused, 'the first control has focus')
  deflect(state, 'left')
  expect.truthy(two.state.focused, 'a free hand moves focus')

  local beams = assert(session:observe(laser.capability).service)
  local observed = session:observe(interaction.capability)
  local service = assert(observed.service)
  local grab = assert(service:begin(assert(observed.context), {
    target = assert(service:targetFor(fixture.surface(state))),
    interactor = assert(beams:pointer 'right'),
  }))
  deflect(state, 'left')
  expect.truthy(two.state.focused, 'no hand moves focus while a ray drives a session')
  press(state, 'left', 'y')
  expect.truthy(two.state.focused, 'nor does the upper face button dismiss')
  grab:commit()
  deflect(state, 'left')
  expect.truthy(three.state.focused, 'traversal resumes once the session ends')

  local geometry = fixture.geometry(state)
  controls:aim(geometry, geometry.logicalWidth / 2, geometry.logicalHeight / 2, 'left')
  controls:step()
  expect.truthy(assert(beams:pointer 'left').hovered, 'the left ray points at the panel')
  controls:axis('left', 0, 1)
  controls:step()
  controls:axis('left', 0, 0)
  controls:step()
  expect.truthy(three.state.focused, 'a hand whose ray points at a surface does not move focus')
  controls:axis('right', 0, 1)
  controls:step()
  controls:axis('right', 0, 0)
  controls:step()
  expect.truthy(two.state.focused, 'while the other, free hand still does')
  controls:close()
end)

return test
