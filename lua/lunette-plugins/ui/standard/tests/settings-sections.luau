-- Covers the sections of the Settings popup: the popup places the sections outlet beside its own controls with the
-- surface it edits, and `openSettings` opens the popup of the Panel that stands for a surface and leaves an open one
-- as it is.
local testing = require '@testing'
local adapter = require '@lunette-plugin/adapter'
local fixture = require '@testing/ui-host'
local uiHost = require '@lunette-contracts/ui-host'
local uiComponents = require '@lunette-contracts/ui-components'
local expect = testing.expect
local test = testing.suite()

local SECTIONS = `header/band/settings/popup/sections/{uiHost.keyOf 'test/settings-section'}`

-- Contributes a section that records the surface each placement edits.
local function contributor(seen: { any }): any
  return adapter.define {
    name = 'test/settings-section',
    requires = { uiHost.capability, uiComponents.capability },
    init = function(context: adapter.Context): ()
      local c = context:require(uiComponents.capability)
      context:require(uiHost.capability):contribute(context, uiComponents.settingsSections, {
        bind = function(mount: uiHost.OutletMount): ()
          mount:bind {
            render = function(): ()
              table.insert(seen, mount:props().surface)
              mount:submit(c.Text { key = 'note', text = 'Contributed' })
            end,
          }
        end,
      })
    end,
  }
end

local function show(state: fixture.State, propertiesControl: boolean?): ()
  local c = assert(state.components)
  fixture.show(
    state,
    c.Panel {
      title = 'Workspace',
      propertiesControl = propertiesControl,
      c.Body { key = 'body', c.Text { key = 'text', text = 'Content' } },
    }
  )
end

test("the popup places the contributed sections with the panel's surface, and another plugin can open it", function()
  local seen: { any } = {}
  local state = fixture.boot { standard = true, width = 0.6, height = 0.5, plugins = { contributor(seen) } }
  show(state)
  local components = assert(state.components)
  local surface = assert(state.panel:surface())
  expect.equal(state.panel:find(`{SECTIONS}/note`), nil, 'a closed popup places no section')
  expect.falsy(components:openSettings {} :: any, 'a surface that no Panel stands for opens nothing')
  expect.truthy(components:openSettings(surface), 'the Panel that stands for the surface opens its popup')
  state.fixture:step()
  expect.truthy(state.panel:find 'header/band/settings/popup/body/bend', 'with its own controls')
  expect.truthy(state.panel:find(`{SECTIONS}/note`), 'beside the contributed section')
  expect.equal(seen[#seen], surface, 'which edits the panel that holds the header')

  local track = assert(state.panel:find 'header/band/settings/popup/body/bend/track')
  track.props.onPreview(90)
  state.fixture:step()
  local previewed = state.panel:curve()
  expect.truthy(previewed > 0, 'a preview applies')
  expect.truthy(components:openSettings(surface), 'opening an open popup answers that it is open')
  state.fixture:step()
  expect.equal(state.panel:curve(), previewed, 'and keeps its uncommitted preview')
  fixture.click(state, 'body/text')
  expect.equal(state.panel:curve(), 0, 'so closing it still reverts the preview')
  state.fixture:step()
  expect.falsy(components:closeSettings(surface), 'a closed popup has nothing to close')
  expect.truthy(components:openSettings(surface))
  state.fixture:step()
  expect.truthy(components:closeSettings(surface), 'another plugin closes the popup too')
  state.fixture:step()
  expect.falsy(components:closeSettings(surface), 'once')
  state.fixture:close()
end)

test('a panel without a Settings control has no popup to open', function()
  local state = fixture.boot { standard = true, width = 0.6, height = 0.5 }
  show(state, false)
  expect.falsy(assert(state.components):openSettings(assert(state.panel:surface())), 'nothing opens')
  state.fixture:close()
end)

return test
