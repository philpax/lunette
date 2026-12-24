local testing = require '@testing'
local expect = testing.expect
local uiHost = require '@lunette-contracts/ui-host'
local fixture = require './support/vr-manager'
local graph = require '../private/inspection/graph'
local projection = require '../private/inspection/projection'
local test = testing.suite()

local session = fixture.session

test('the graph view selects plugins and relationships by pointing at them', function()
  session({}, function(env: fixture.Environment): ()
    env:open()
    env:click 'main/browser/toolbar/view/track/graph-view'
    env.controls:step()
    local manager = assert(env:entry 'desktop/manager')
    local card = 'main/browser/graph/canvas/node-' .. uiHost.keyOf(manager.instanceId)
    env:click(card)
    expect.equal(env:node('header/band/detail').props.text, 'desktop/manager', 'the node selects its entry')
    expect.truthy(
      env:node('main/sidebar/lifecycle/remove/face').props.disabledReason,
      'a protected entry explains why it cannot be removed'
    )
    -- Focusing first keeps the node inside the canvas as the zoom grows around the canvas centre.
    env:click 'main/browser/camera/focus'
    local before = env:node(card):panelBounds()
    env:click 'main/browser/camera/zoom-in'
    expect.truthy(env:node(card):panelBounds().width > before.width, 'Zoom in enlarges the nodes')
    env:click 'main/browser/filters/mode/track/providers'
    env:click 'main/browser/camera/focus'
    env:click 'main/browser/camera/zoom-out'
    env:click 'main/browser/camera/zoom-out'
    local edge: graph.Edge? = nil
    for _, candidate in projection.snapshot(env.services.composition:snapshot()).graph.edges do
      if candidate.from == manager.instanceId and candidate.kind == 'dependency' then
        edge = candidate
        break
      end
    end
    local bound = assert(edge, 'the manager has a bound provider')
    env:click('main/browser/graph/canvas/edge-' .. uiHost.keyOf(bound.id))
    expect.equal(env:node('main/sidebar/details/lines/line-1').props.text, bound.label, 'the label selects its edge')
  end)
end)

test('Search filters with the VR keyboard and returns the keyboard when it is submitted', function()
  session({}, function(env: fixture.Environment): ()
    env:open()
    env:click 'main/browser/toolbar/search'
    expect.truthy(env.services.display:isVisible(), 'the search field takes the shared keyboard')
    env:key 'Text'
    expect.equal(env:node('footer/status').props.text, 'Search: next', 'typing narrows the search')
    expect.truthy(env:node 'main/browser/entries-box/empty', 'no entry matches the query')
    env:key 'Enter'
    expect.equal(env.panels['desktop/manager']:find 'main/browser/search-field', nil, 'Enter closes the search')
    expect.equal(env.services.focus:focused(), nil, 'the search returns the keyboard')
    env:click 'main/browser/toolbar/clear-filter'
    expect.truthy(env:node('main/browser/entries-box/entries/' .. uiHost.keyOf 'desktop/manager'), 'the filter clears')
  end)
end)

return test
