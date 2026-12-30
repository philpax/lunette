-- Covers the Transform section in a toolkit panel's own Settings popup: its content size counts layout units, a width
-- entry scales the panel and a content entry reflows it, and without a history or a selection provider the section
-- offers no undo, redo, or done action.
local testing = require '@testing'
local fixture = require '@testing/ui-host'
local uiHost = require '@lunette-contracts/ui-host'
local keys = require '@lunette-contracts/keys'
local inspector = require '../'
local expect = testing.expect
local test = testing.suite()

local SECTION = `header/band/settings/popup/sections/{uiHost.keyOf 'desktop/inspector/section'}/transform`

local function enter(state: fixture.State, path: string, text: string): ()
  fixture.click(state, `{SECTION}/{path}`)
  state.fixture:step()
  local focusContract = require '@lunette-contracts/focus'
  local observed = assert(state.fixture.session):observe(focusContract.capability)
  local source = assert(observed.service):newSource(assert(observed.context))
  source:key { code = keys.CODES['end'] }
  for _ = 1, 12 do
    source:key { code = keys.CODES.backspace }
  end
  source:text(text)
  source:key { code = keys.CODES.enter }
  state.fixture:step()
end

local function shown(state: fixture.State, path: string): uiHost.Node
  return assert(state.panel:find(`{SECTION}/{path}`), `no node at {path}`)
end

test("a toolkit panel's section edits its layout size and scale, and offers only what its providers run", function()
  local state = fixture.boot {
    standard = true,
    width = 0.6,
    height = 0.5,
    plugins = { { definition = inspector.definition, config = {} } },
  }
  local c = assert(state.components)
  fixture.show(
    state,
    c.Panel { title = 'Workspace', c.Body { key = 'body', c.Text { key = 'text', text = 'Content' } } }
  )
  fixture.click(state, 'header/band/settings/gear')
  state.fixture:step()
  expect.equal(shown(state, 'content/fields/contentWidth').props.value, '0.6', 'the content width is in layout units')
  expect.equal(shown(state, 'content/fields/contentWidth').props.unit, nil, 'which are not pixels')
  expect.equal(shown(state, 'content/density/density').props.value, '1', 'at one layout unit per metre')
  enter(state, 'size/fields/width', '0.9')
  expect.near(assert(state.panel:surface()).width, 0.9, 1e-6, 'a width scales the panel')
  expect.near((state.panel:size()), 0.6, 1e-6, 'and keeps its layout size')
  expect.equal(shown(state, 'content/fields/contentWidth').props.value, '0.6', 'and keeps its layout')
  enter(state, 'content/fields/contentWidth', '0.8')
  expect.near((state.panel:size()), 0.8, 1e-6, 'a content width reflows the layout')
  expect.near(assert(state.panel:surface()).width, 1.2, 1e-6, 'at the kept scale')
  enter(state, 'content/density/density', '1')
  expect.near((state.panel:size()), 1.2, 1e-6, 'a density reflows it too')
  expect.near(assert(state.panel:surface()).width, 1.2, 1e-6, 'at the kept width')
  expect.equal(state.panel:find(`{SECTION}/actions/undo`), nil, 'no history provider runs, so no undo shows')
  expect.equal(state.panel:find(`{SECTION}/actions/done`), nil, 'and no selection provider, so no done')
  state.fixture:close()
end)

return test
