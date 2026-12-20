-- Covers the Transform section and the selection: selecting a panel opens its Settings popup at the section, which
-- offers Done while the panel is selected, the adjust action in the context menu does the same, and the gizmo's hide
-- and frame-axes toggles sit in the section through its outlet.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local surfaces = require '@lunette-contracts/surfaces'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local CONTROLS = `controls/{uiHost.keyOf 'desktop/gizmo/controls'}/gizmo/`

test('selecting a panel opens its Settings popup at the Transform section, whose Done clears the selection', function()
  local env = fixture.new()
  expect.equal(env:node 'title', nil, 'the popup starts closed')
  local target = assert(env.service:targetFor(env.window :: any))
  assert(env.selection:select(target))
  env.running:step()
  env.running:step()
  expect.truthy(env:node 'title', 'selecting the window opens its popup at the Transform section')
  expect.truthy(env:node '/settings/popup/body/transform-lock', "beside the popup's own controls")
  expect.truthy(env:node 'actions/done', 'which offers Done while the window is selected')
  env:click 'actions/done'
  expect.equal(#env.selection:targets(), 0, 'Done clears the selection')
  env.running:step()
  expect.equal(env:node 'actions/done', nil, 'and the section no longer offers it')
  expect.truthy(env:node 'title', 'while the section stays for the open popup')
  env:enter('x', '0.5')
  expect.equal(env:shown 'x', '0.5', 'and still edits the window')
  env:close()
end)

test("the adjust action opens the popup, and the gizmo's toggles in the section hide it and switch its axes", function()
  local env = fixture.new { entries = { 'desktop/gizmo' } }
  local offered = assert(env.running.session):observe(surfaces.capability).service :: surfaces.Service
  local function gizmos(): number
    local count = 0
    for _, surface in offered:all() do
      if surface.setPose == nil and surface.width == nil then
        count += 1
      end
    end
    return count
  end
  env:click '/menu/control'
  env:click(`/menu/popup/{uiHost.keyOf 'selection/adjust'}`)
  env.running:step()
  expect.equal(#env.selection:targets(), 1, 'the adjust action selects the window')
  expect.truthy(env:node 'title', 'and opens its popup at the Transform section')
  expect.equal(gizmos(), 1, 'the selected window shows its gizmo')
  local hidden = assert(env:node(CONTROLS .. 'hidden'), 'the section places the toggle that hides the gizmo')
  expect.equal(hidden.props.value, false, 'which starts off')
  env:click(CONTROLS .. 'hidden')
  expect.equal(gizmos(), 0, 'pressing it hides the gizmo')
  expect.equal(assert(env:node(CONTROLS .. 'hidden')).props.value, true, 'and the toggle shows it')
  expect.truthy(env:node 'title', 'while the section stays')
  env:click(CONTROLS .. 'frame-axes')
  expect.equal(assert(env:node(CONTROLS .. 'frame-axes')).props.value, true, 'the axes toggle switches to the frame')
  env:close()
end)

return test
