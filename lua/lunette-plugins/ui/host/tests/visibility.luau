local testing = require '@testing'
local fixture = require '@testing/ui-host'
local adapter = require '@lunette-plugin/adapter'
local focus = require '@lunette-contracts/focus'
local uiHost = require '@lunette-contracts/ui-host'

local expect = testing.expect
local test = testing.suite()

test('scoped hiding combines across owners without changing owner visibility or panel identity', function()
  local state = fixture.boot { width = 0.3, height = 0.2, standard = true }
  local service, panel = state.service, state.panel
  local session = assert(state.fixture.session)
  local observer = session:observe(uiHost.capability)
  local owner = assert(observer.context)
  local focused = assert(session:observe(focus.capability).service)
  local c = assert(state.components)
  fixture.show(state, c.TextField { value = '', onChange = function() end })
  expect.truthy(service:nextPanel(), 'the panel holds focus before hiding')
  local surface = assert(panel:surface())
  local first = service:setPanelHidden(state.owner, panel, true)
  expect.equal(service:setPanelHidden(state.owner, panel, true), first, 'one effect per owner')
  local second = service:setPanelHidden(owner, panel, true)
  expect.truthy(panel.hidden and surface.hidden, 'the handle and the surface report hiding')
  expect.equal(panel:surface(), surface, 'the surface handle survives hiding')
  expect.falsy(panel.dead, 'hiding does not close the panel')
  expect.falsy(focused:focused(), 'hiding withdraws focus')
  expect.falsy(service:nextPanel(), 'traversal does not reacquire focus on the hidden panel')
  expect.equal(#service:panels(), 1, 'hidden panels stay registered')
  first:dispose()
  expect.truthy(panel.hidden, "disposing one effect leaves the other owner's hide")
  service:setPanelHidden(state.owner, panel, false)
  expect.truthy(panel.hidden, "clearing one owner does not clear another owner's hide")
  panel:setVisible(false)
  observer.instance:disable()
  expect.truthy(panel.hidden, 'ending a hide owner does not override creator visibility')
  panel:setVisible(true)
  expect.falsy(panel.hidden, 'ending the owner released its hide')
  second:dispose()
  expect.equal(panel:surface(), surface, 'showing uses the same surface')
  state.fixture:close()
end)

test('attachments, dialogs, and portals disappear with the opener and return without remounting', function()
  local state = fixture.boot { width = 0.3, height = 0.2, standard = true }
  local host, owner, panel = state.service, state.owner, state.panel
  local surface = assert(panel:surface())
  local attached =
    host:newPanel(owner, { name = 'attachment', presentation = 'attach', target = surface, height = 0.05 })
  local dialog =
    host:newPanel(owner, { name = 'dialog', presentation = 'dialog', parent = panel, width = 0.2, height = 0.1 })
  local c = assert(state.components)
  fixture.show(state, c.Panel { uiHost.element('lunette/portal', { key = 'overlay', c.Text { text = 'Overlay' } }) })
  local function overlayShown(): boolean
    for _, registration in host:inspect().registrations do
      if registration.name == 'host-test/overlay' then
        return registration.details.visible == true
      end
    end
    return false
  end
  expect.truthy(attached.workspaceExcluded and dialog.workspaceExcluded, 'a dependant does not join independently')
  expect.truthy(overlayShown(), 'the portal supplies a drawn overlay')
  expect.falsy(attached.hidden or dialog.hidden, 'both dependants start shown')
  local hiding = host:setPanelHidden(owner, panel, true)
  expect.truthy(attached.hidden and dialog.hidden, 'both dependants hide immediately')
  expect.falsy(overlayShown(), 'the overlay hides immediately')
  hiding:dispose()
  expect.falsy(attached.hidden or dialog.hidden, 'both dependants return immediately')
  expect.truthy(overlayShown(), 'the overlay is restored')
  dialog:setVisible(false)
  panel:setVisible(false)
  panel:setVisible(true)
  expect.truthy(dialog.hidden, 'the dialog owner retains its own visibility')
  state.fixture:close()
end)

test('an attachment follows the hidden flag of an external surface without closing', function()
  local state = fixture.boot { width = 0.3, height = 0.2 }
  local target: any = { dead = false, hidden = false, width = 0.3, height = 0.2, pose = lovr.math.newMat4() }
  local attached = state.service:newPanel(state.owner, {
    name = 'external attachment',
    presentation = 'attach',
    target = target,
    height = 0.05,
  })
  local surface = assert(attached:surface())
  target.hidden = true
  state.fixture:step()
  expect.truthy(attached.hidden, 'the attachment follows a target that is hidden but live')
  target.hidden = false
  state.fixture:step()
  expect.falsy(attached.hidden, 'the attachment reappears when the target returns')
  expect.equal(attached:surface(), surface, 'the attachment is still registered')
  state.fixture:close()
end)

test('workspace exclusion and the essential hide-all exemption are independent', function()
  local state = fixture.boot { width = 0.3, height = 0.2 }
  local host, owner = state.service, state.owner
  local excluded = host:newPanel(owner, { name = 'excluded', workspaceExcluded = true })
  local essential = host:newPanel(owner, { name = 'essential', essential = true })
  expect.truthy(excluded.workspaceExcluded, 'creator exclusion is published')
  expect.falsy(essential.workspaceExcluded, 'essential does not imply exclusion')
  local all = host:hidePanels(owner)
  expect.truthy(excluded.hidden, 'hide-all still hides the excluded panel')
  expect.falsy(essential.hidden, 'hide-all leaves the essential panel visible')
  local one = host:setPanelHidden(owner, essential, true)
  expect.truthy(essential.hidden, 'a scoped hide still hides the essential panel')
  all:dispose()
  expect.truthy(essential.hidden, 'releasing hide-all does not release a scoped hide')
  one:dispose()
  state.fixture:close()
end)

test('listeners distinguish restoring, reopening, explicitly closing, and ending a creator', function()
  local state = fixture.boot { width = 0.3, height = 0.2 }
  local host, owner = state.service, state.owner
  local events: { string } = {}
  host:onPanelAdded(owner, {
    run = function(panel: uiHost.Panel, options: uiHost.PanelOptions): ()
      expect.falsy(panel.dead, 'added panels are live')
      table.insert(events, 'added:' .. (options.openReason or 'default'))
    end,
  })
  host:onPanelOpened(owner, {
    run = function(_panel: uiHost.Panel): ()
      table.insert(events, 'opened')
    end,
  })
  host:onPanelRemoved(owner, {
    run = function(panel: uiHost.Panel, reason: uiHost.RemovalReason): ()
      expect.truthy(panel.dead, 'removed panels are dead')
      for _, entry in host:panels() do
        expect.truthy(entry.panel ~= panel, 'removed panels are not enumerated')
      end
      table.insert(events, reason)
    end,
  })
  local creator: uiHost.Panel
  local instance = assert(state.fixture.session):use(adapter.define {
    name = 'testing/persisted-creator',
    requires = { uiHost.capability },
    init = function(context: adapter.Context): ()
      creator = context:require(uiHost.capability):newPanel(context, {
        name = 'persisted',
        persistenceKey = 'main',
        openReason = 'restore',
      })
    end,
  })
  expect.equal(table.concat(events, ','), 'added:restore', 'restoration does not request reassignment')
  local key = assert(creator.persistenceKey)
  creator:requestOpen()
  instance:disable()
  creator:requestOpen()
  expect.equal(table.concat(events, ','), 'added:restore,opened,owner-ended', 'requests and owner removal are distinct')
  instance:enable()
  expect.equal(creator.persistenceKey, key, 'reactivation keeps the key')
  local explicit = host:newPanel(owner, { name = 'explicit', persistenceKey = 'main' })
  expect.truthy(explicit.persistenceKey ~= key, 'creator entry ids scope the same local key')
  explicit:destroy()
  expect.equal(
    table.concat(events, ','),
    'added:restore,opened,owner-ended,added:restore,added:default,opened,explicit'
  )
  state.fixture:close()
end)

return test
