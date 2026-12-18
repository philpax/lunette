local testing = require '@testing'
local expect = testing.expect
local plugin = require '@lunette-plugin'
local schema = require '@lunette-plugin/schema'
local uiHost = require '@lunette-contracts/ui-host'
local fixture = require './support/vr-manager'
local test = testing.suite()

type Settings = { title: string }

local CONFIGURE = 'main/sidebar/configure/'

local session = fixture.session

test('a saved option is marked, and Forget saved and the Saved tab return it to main.luau', function()
  local current: Settings?
  local definition = plugin.consumer({
    name = 'vr-saved-editor',
    schema = schema.object { title = schema.default(schema.string()) 'initial' },
    init = function(_context: plugin.Context, settings: Settings): ()
      current = settings
    end,
  }).definition
  local saved = {
    overrides = { ['vr-saved-editor'] = { title = 'saved' } } :: { [string]: { [string]: unknown } },
    write = function() end,
    report = function(message: string)
      error(message, 0)
    end,
    storable = function(): boolean
      return true
    end,
  }
  session({ { id = 'vr-saved-editor', definition = definition } }, function(env: fixture.Environment): ()
    expect.equal(assert(current).title, 'saved', 'the saved title applies')
    env:open()
    env:select 'vr-saved-editor'
    env:click 'main/sidebar/tabs/track/configure'
    local row = CONFIGURE .. 'rows-box/rows/' .. uiHost.keyOf 'row/s:title'
    expect.equal(env:node(row).props.title, '"title" *', 'the saved option is marked')
    expect.truthy(
      string.find(env:node(row).props.detail, 'main.luau: not set', 1, true),
      'with the value main.luau gives it'
    )
    env:click(row)
    env:click(CONFIGURE .. 'draft/forget-saved')
    expect.equal(assert(current).title, 'initial', 'Forget saved returns the option to main.luau')
    expect.equal(saved.overrides['vr-saved-editor'], nil, 'and removes it from the saved settings')

    saved.overrides['vr-saved-editor'] = { title = 'again' }
    env:click 'main/sidebar/tabs/track/saved'
    local item = 'main/sidebar/saved/saved-box/saved-list/' .. uiHost.keyOf 'vr-saved-editor/title'
    expect.equal(env:node(item).props.trailing, '"again"', 'the Saved tab lists the saved value')
    env:click(item)
    env:click 'main/sidebar/saved/saved-actions/forget-selected'
    expect.equal(saved.overrides['vr-saved-editor'], nil, 'Forget removes the selected setting')
  end, { saved = saved })
end)

test('the wrist menu opens the manager, the VR keyboard edits a field, and Apply reconfigures', function()
  local current: Settings?
  local definition = plugin.consumer({
    name = 'vr-workflow-editor',
    schema = schema.object { title = schema.default(schema.string()) 'initial' },
    init = function(_context: plugin.Context, settings: Settings): ()
      current = settings
    end,
  }).definition
  session({ { id = 'vr-workflow-editor', definition = definition } }, function(env: fixture.Environment): ()
    expect.falsy(env:visible(), 'the manager starts hidden')
    env:openFromWristMenu()
    expect.truthy(env:visible(), 'Plugins opens the manager')
    env:select 'vr-workflow-editor'
    env:click 'main/sidebar/tabs/track/configure'
    env:click(CONFIGURE .. 'rows-box/rows/' .. uiHost.keyOf 'row/s:title')
    expect.truthy(env.services.display:isVisible(), 'the edit field takes the shared keyboard')
    env:key 'All'
    env:key 'Text'
    env:click(CONFIGURE .. 'text/edit-actions/confirm')
    expect.equal(assert(current).title, 'initial', 'Confirm changes only the draft')
    env:click(CONFIGURE .. 'draft/apply')
    expect.equal(assert(current).title, 'next', 'Apply reconfigures the entry')
    env:click 'header/band/close'
    expect.falsy(env:visible(), 'Close hides the manager')
    expect.equal(env.services.focus:focused(), nil, 'Close releases the keyboard route')
  end, { wristMenu = true })
end)

return test
