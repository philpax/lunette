local testing = require '@testing'
local expect = testing.expect
local plugin = require '@lunette-plugin'
local uiHost = require '@lunette-contracts/ui-host'
local fixture = require './support/vr-manager'
local test = testing.suite()

local session = fixture.session

test('Remove asks for confirmation in a dialog, and Cancel keeps the entry', function()
  local definition = plugin.consumer({
    name = 'vr-removable',
    init = function(_context: plugin.Context, _settings: {}): () end,
  }).definition
  session({ { id = 'vr-removable', definition = definition } }, function(env: fixture.Environment): ()
    env:open()
    env:select 'vr-removable'
    env:click 'main/sidebar/lifecycle/remove'
    local dialog = env:node('face/header/band/title', 'desktop/manager/confirm')
    expect.equal(dialog.props.text, 'Remove vr-removable?', 'the dialog names the action and the entry')
    env:click 'main/sidebar/lifecycle/remove'
    expect.truthy(env:entry 'vr-removable', 'the dialog blocks presses on the manager')
    env:click('face/content/actions/cancel', 'desktop/manager/confirm')
    expect.truthy(env.panels['desktop/manager/confirm'].dead, 'Cancel closes the dialog')
    expect.truthy(env:entry 'vr-removable', 'Cancel keeps the entry')
    env:click 'main/sidebar/lifecycle/remove'
    env:click('face/content/actions/confirm', 'desktop/manager/confirm')
    expect.equal(env:entry 'vr-removable', nil, 'confirming removes the entry')
    env:click 'main/sidebar/tabs/track/catalog'
    local catalogRow = 'main/sidebar/catalog/catalog-box/catalog-list/' .. uiHost.keyOf 'vr-removable'
    env:reveal('main/sidebar/catalog/catalog-box', catalogRow)
    env:click(catalogRow)
    env:click 'main/sidebar/catalog/catalog-actions/load'
    expect.equal(assert(env:entry 'vr-removable').state, 'active', 'Catalog loads the removed entry again')
  end)
end)

return test
