local testing = require '@testing'
local fixture = require '@testing/ui-host'
local menu = require '@lunette-contracts/menu'
local uiHost = require '@lunette-contracts/ui-host'
local expect = testing.expect
local test = testing.suite()

test('the gallery starts closed, opens from the wrist menu, and closes from its header', function()
  local state = fixture.boot {
    standard = true,
    plugins = {
      require('@lunette-plugins/menu/action-registry').definition,
      require('@lunette-plugins/ui/notifications').definition,
      require('../init').definition,
    },
  }
  local menus = assert(assert(state.fixture.session):observe(menu.capability).service)
  state.fixture:step()
  expect.equal(state.service:find 'Widget gallery:body', nil, 'the gallery starts closed')
  expect.equal(menus:invoke('dev/ui-gallery/open').kind, 'invoked')
  state.fixture:step()
  state.fixture:step()
  local close = assert(state.service:find 'Widget gallery:header/band/close', 'the open gallery has a close button')
  state.fixture:click(fixture.nodeGeometry(close), 0.5, 0.5)
  state.fixture:step()
  expect.equal(state.service:find 'Widget gallery:body', nil, 'the close button closes the gallery')
  expect.equal(menus:invoke('dev/ui-gallery/open').kind, 'invoked')
  state.fixture:step()
  state.fixture:step()
  expect.truthy(state.service:find 'Widget gallery:body', 'the action opens the gallery again')
  local gallery: uiHost.Panel
  for _, entry in state.service:panels() do
    if entry.panel.name == 'Widget gallery' then
      gallery = entry.panel
    end
  end
  local hidden = state.service:setPanelHidden(state.owner, gallery, true)
  local reopened: uiHost.Panel? = nil
  state.service:onPanelOpened(state.owner, {
    run = function(panel: uiHost.Panel): ()
      reopened = panel
      hidden:dispose()
    end,
  })
  expect.equal(menus:invoke('dev/ui-gallery/open').kind, 'invoked')
  expect.equal(reopened, gallery, 'a hidden gallery is reopened on the same panel')
  expect.falsy(gallery.hidden or gallery.dead, 'the reopen request reveals the existing gallery')
  expect.equal(menus:invoke('dev/ui-gallery/open').kind, 'invoked')
  state.fixture:step()
  expect.equal(state.service:find 'Widget gallery:body', nil, 'the action closes the open gallery')
  state.fixture:close()
end)

return test
