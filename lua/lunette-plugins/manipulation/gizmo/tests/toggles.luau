-- Covers the hide and frame-axes toggles that the gizmo contributes to the Transform section's outlet: a controller
-- presses each in a panel that places the outlet, as the inspector's section does, which saves the setting and applies
-- it to the gizmo at once.
local testing = require '@testing'
local plugin = require '@lunette-plugin'
local uiHost = require '@lunette-contracts/ui-host'
local uiComponents = require '@lunette-contracts/ui-components'
local transform = require '@lunette-contracts/transform'
local panelsContract = require '@lunette-contracts/panels'
local selectionContract = require '@lunette-contracts/selection'
local interaction = require '@lunette-contracts/interaction'
local surfaces = require '@lunette-contracts/surfaces'
local ui = require '@lunette-plugins/ui/react'
local geometry = require '@lunette-plugins/manipulation/gizmo-geometry'
local vrUi = require '@testing/vr-ui'
local uiPanels = require '@testing/ui-panels'
local gizmo = require '../'
local expect = testing.expect
local test = testing.suite()

local PANEL = 'testing/transform'
local CONTROLS = 'body/controls/' .. uiHost.keyOf 'desktop/gizmo/controls' .. '/gizmo/'

-- A panel that places the Transform section's outlet, as the inspector's section does, beside the head.
local section = plugin.consumer<<{}, {}>>({
  name = 'testing/transform-section',
  requires = { uiHost.capability, uiComponents.capability },
  init = function(context: plugin.Context, _settings: {}): ()
    local host = context:require(uiHost.capability)
    local components = context:require(uiComponents.capability)
    local panel = host:newPanel(context, {
      name = PANEL,
      width = 0.4,
      height = 0.3,
      pose = lovr.math.newMat4():translate(0, 1.5, -0.6),
    })
    local Section = ui.component('TransformSection', function(_props: {}?): ui.Child
      local c = ui.useComponents()
      return c.Panel {
        width = 0.4,
        title = 'Transform',
        c.Body { key = 'body', c.Outlet { key = 'controls', outlet = transform.controls, props = {} } },
      }
    end)
    ui.mount(panel, Section {}, { components = components, owner = context })
  end,
}).definition

test('the toggles in the Transform section hide the gizmo and switch its axes, and save both', function()
  local saved: { { [string]: unknown } } = {}
  local panels = uiPanels.new()
  local running = vrUi.boot({
    'frame',
    'surfaces',
    'drops',
    'focus',
    'interaction',
    'theme',
    'laser',
    'desktop/pointing',
    panels.entry,
    'ui-standard',
    'panels',
    'history',
    'selection',
    { id = 'desktop/gizmo', definition = gizmo.definition, config = {} },
  }, {
    save = function(_id: string, changes: { [string]: unknown }): ()
      table.insert(saved, table.clone(changes))
    end,
  })
  local session = assert(running.session)
  session:use(section)
  local registry = assert(session:observe(panelsContract.capability).service)
  local owner = assert(session:observe(panelsContract.capability).context)
  local service = assert(session:observe(interaction.capability).service)
  local offered = assert(session:observe(surfaces.capability).service)
  local selection = assert(session:observe(selectionContract.capability).service)
  local source = running.native.newWindow(1)
  source.width, source.height = 800, 600
  local pose = lovr.math.newMat4():translate(0.6, 1.5, -1):rotate(0.5, 0, 1, 0)
  local window = registry:fromWindow(owner, source, { pose = pose, width = 0.8 })
  running:step()
  assert(selection:select(assert(service:targetFor(window :: any))))
  running:step()
  local function gizmos(): number
    local count = 0
    for _, surface in offered:all() do
      if surface.setPose == nil and surface.width == nil then
        count += 1
      end
    end
    return count
  end
  expect.equal(gizmos(), 1, 'the selected window shows its gizmo')
  -- The handle that a ray from the head meets at the middle of the x arrow that the frame's axes would place.
  local function frameArrow(): number?
    local head = vector.pack(lovr.headset.getPosition 'head')
    local placement = geometry.place(
      { pose = window.pose, width = window.width, height = window.height, curve = 0, curveAxis = 0 },
      { head = head, angle = math.rad(6), frameAxes = true }
    )
    local arrow = geometry.shape(placement, geometry.HANDLES[1]) :: any
    for _, surface in offered:all() do
      if surface.setPose == nil and surface.width == nil then
        return (surface:raycast(head, vector.normalize((arrow.neck + arrow.tip) / 2 - head)))
      end
    end
    return nil
  end
  expect.truthy(frameArrow() ~= 1, "the handles start on the window's own axes")
  local hidden = assert(panels:node(PANEL, CONTROLS .. 'hidden'), 'the section shows the hide toggle')
  expect.equal(hidden.props.value, false, 'which starts off')
  panels:click(running, PANEL, CONTROLS .. 'hidden')
  expect.equal(gizmos(), 0, 'pressing it hides the gizmo')
  expect.equal(saved[#saved].hidden, true, 'and saves the hidden state')
  expect.equal(assert(panels:node(PANEL, CONTROLS .. 'hidden')).props.value, true, 'the toggle shows it')
  panels:click(running, PANEL, CONTROLS .. 'hidden')
  expect.equal(gizmos(), 1, 'pressing it again shows the gizmo')
  expect.equal(saved[#saved].hidden, false, 'and saves that')
  panels:click(running, PANEL, CONTROLS .. 'frame-axes')
  expect.equal(saved[#saved].frameAxes, true, 'the axes toggle saves the frame axes')
  expect.equal(assert(panels:node(PANEL, CONTROLS .. 'frame-axes')).props.value, true, 'and shows them')
  expect.equal(frameArrow(), 1, "and the handles follow the frame's axes")
  session:close()
end)

return test
