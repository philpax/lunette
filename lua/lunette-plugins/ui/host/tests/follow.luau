-- Covers what a toolkit panel answers the mouse cursor: which points are on its frame, and whether motion onto its content
-- gives it keyboard focus.
local testing = require '@testing'
local fixture = require '@testing/ui-host'
local uiHost = require '@lunette-contracts/ui-host'
local focus = require '@lunette-contracts/focus'
local expect = testing.expect
local test = testing.suite()

local function centre(node: uiHost.Node): (number, number)
  local bounds = node:panelBounds()
  return bounds.x + bounds.width / 2, bounds.y + bounds.height / 2
end

test('the header band and its controls are frame, and the body and what a control opens are content', function()
  local state = fixture.boot { width = 0.3, height = 0.3, standard = true }
  local c = assert(state.components)
  fixture.show(
    state,
    c.Panel {
      title = 'Title',
      onClose = function(): () end,
      c.Body { key = 'body', c.Button { key = 'one', label = 'One' } },
    }
  )
  local surface: any = assert(state.panel:surface())
  local close = assert(state.panel:find 'header/band/close')
  expect.truthy(surface:frameAt(centre(assert(state.panel:find 'header/band'))), 'the band')
  expect.truthy(surface:frameAt(centre(close)), 'and its close control')
  expect.falsy(surface:frameAt(centre(assert(state.panel:find 'body/one'))), 'but no control of the body')
  assert(state.fixture.session):close()
end)

test('motion gives focus to a panel that takes input, once, and not to one that does not', function()
  local state = fixture.boot { width = 0.3, height = 0.3, standard = true }
  local service = assert(assert(state.fixture.session):observe(focus.capability).service)
  local c = assert(state.components)
  fixture.show(state, c.Panel { c.Body { key = 'body', c.TextField { key = 'field', value = 'text' } } })
  local surface: any = assert(state.panel:surface())
  expect.truthy(surface:followFocus(), 'the panel takes focus')
  local handle = assert(service:focused())
  expect.equal(service:focusedSurface(), surface, 'and the focus service names its surface')
  expect.truthy(surface:followFocus(), 'again')
  expect.equal(service:focused(), handle, 'which changes nothing')
  state.panel:setLocked(true)
  handle:blur()
  expect.falsy(surface:followFocus(), 'a locked panel takes none')
  state.panel:setLocked(false)
  for _, options in { { passive = true }, { inputMethod = true } } :: { { [string]: boolean } } do
    local given: { [string]: any } = table.clone(options :: any)
    given.name, given.width, given.height = 'beside', 0.1, 0.1
    local beside = state.service:newPanel(state.owner, given :: any)
    state.fixture:step()
    expect.falsy((assert(beside:surface()) :: any):followFocus(), 'nor does a panel beside the work')
    beside:destroy()
  end
  expect.truthy(surface:followFocus(), 'the panel takes it once more')
  state.panel:setVisible(false)
  expect.equal(service:focused(), nil, 'and gives it up as it hides')
  assert(state.fixture.session):close()
end)

return test
