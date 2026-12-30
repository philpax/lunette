-- Covers the host in a workspace frame other than the default: panels draw where the frame carries them, a fingertip
-- tracked in runtime space presses them, panels open ahead of the head in the frame, and a placement saved before the
-- frame existed opens unchanged.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local fixture = require '@testing/ui-host'
local presentation = require '../private/presentation'
local expect = testing.expect
local test = testing.suite()
local element = uiHost.element

-- Two metres along x and turned a quarter turn left, so the frame's forward is runtime -x.
local FRAME = lovr.math.newMat4():translate(2, 0, 0):rotate(math.pi / 2, 0, 1, 0)

local function button(log: { string }, activated: () -> ()): fixture.State
  local state = fixture.boot {
    workspaceFrame = FRAME,
    setup = function(service: uiHost.Service, owner: any)
      fixture.registerKinds(service, owner, log)
    end,
  }
  fixture.show(
    state,
    element('test/column', {
      padding = 0.01,
      element('test/swatch', { key = 'swatch' }),
      element(
        'test/button',
        { key = 'go', onActivate = activated, element('test/leaf', { width = 0.04, height = 0.02 }) }
      ),
    })
  )
  return state
end

test('a panel draws where the frame carries it, and a fingertip tracked in runtime space presses it', function()
  local log: { string } = {}
  local activations = 0
  local state = button(log, function()
    activations += 1
  end)
  local native = state.fixture.native
  table.clear(native.events.draw)
  state.fixture:draw()
  local centre = vector.pack(lovr.math.newMat4(FRAME):mul(state.panel:pose()):getPosition())
  local near = false
  for _, call in native.events.draw do
    -- The packed panel draws as one instanced mesh, posed by its third argument.
    if call[1] == 'draw' then
      local x, y, z = lovr.math.mat4(call.transform):mul(call[3] :: Mat4):getPosition()
      near = near or vector.magnitude(vector.pack(x, y, z) - centre) < 0.2
    end
  end
  expect.truthy(near, 'the panel draws around its runtime-space centre')

  local node = assert(state.panel:find 'go')
  local bounds = node:panelBounds()
  local width, height = state.panel:size()
  local pose = lovr.math.newMat4(FRAME):mul(state.panel:pose())
  local skeleton = {}
  for joint = 1, 26 do
    skeleton[joint] = { 0, 0, 0, 0.005, 1, 0, 0, 0 }
  end
  local headset = lovr.headset :: any
  headset.getSkeleton = function(device: string): { { number } }?
    return if device == 'hand/right' then skeleton else nil
  end
  state.fixture:tracked('right', true)
  for _, depth in { 0.06, 0.02, 0.008, -0.003, -0.005, 0.004 } do
    local x, y, z =
      pose:mul(bounds.x + bounds.width / 2 - width / 2, height / 2 - bounds.y - bounds.height / 2, 0.003 + depth)
    skeleton[11][1], skeleton[11][2], skeleton[11][3] = x, y, z
    state.fixture:step()
  end
  headset.getSkeleton = nil
  expect.equal(activations, 1, `the fingertip presses the button once: {table.concat(log, ' ')}`)
  state.fixture:close()
end)

test('panels open ahead of the head as the frame sees it, level with the frame', function()
  testing
    .native().events.headPose
    :set(lovr.math.newMat4(FRAME):translate(0, 1.6, 0):rotate(0.3, 0, 1, 0):rotate(1, 1, 0, 0))
  local head = assert(presentation.head(FRAME), 'a tracked head')
  expect.near(vector.magnitude(head.position - vector.pack(0, 1.6, 0)), 0, 1e-5, 'the head in the frame')
  expect.near(head.forward.x, -math.sin(0.3), 1e-5, 'its heading in the frame across')
  expect.near(head.forward.y, 0, 1e-9, 'level with the frame')
  expect.near(head.forward.z, -math.cos(0.3), 1e-5, 'and along')
end)

test('a placement saved before placement memory opens the panel unchanged in the default frame', function()
  local state = fixture.boot {
    config = {
      placed = { ['host-test'] = { position = vector.create(0.4, 1.2, -0.8), rotation = { 0.5, 0, 1, 0 } } },
    },
  }
  local x, y, z, angle = state.panel:pose():getPose()
  expect.near(x, 0.4, 1e-6, 'the saved position across')
  expect.near(y, 1.2, 1e-6, 'up')
  expect.near(z, -0.8, 1e-6, 'along')
  expect.near(angle, 0.5, 1e-6, 'and its rotation')
  state.fixture:close()
end)

return test
