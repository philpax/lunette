-- The plugins that the shipped desktop runs, so that none leaves it unnoticed, and the entry whose work no other test
-- reaches through the whole desktop: host input capture, which the wrist menu starts and ends.
local testing = require '@testing'
local desktop = require '@lunette-desktop'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local ENTRIES = {
  'frame',
  'workspace-frame',
  'theme',
  'surfaces',
  'panels',
  'drops',
  'focus',
  'bindings',
  'interaction',
  'laser',
  'ui-host',
  'ui-standard',
  'keyboard',
  'notifications',
  'accessibility',
  'menu',
  'history',
  'selection',
  'tags',
  'rules',
  'placement',
  'adoption',
  'layouts',
  'layout/arc',
  'errors',
  'pacing',
  'scale',
  'applications',
  'audio',
  'audio-analysis',
  'desktop/render',
  'desktop/decorations',
  'desktop/pointing',
  'desktop/mouse-pointer',
  'desktop/keyboard-focus',
  'desktop/grab',
  'desktop/chords',
  'desktop/snapping',
  'desktop/handles',
  'desktop/gizmo',
  'desktop/inspector',
  'desktop/simulator',
  'desktop/input',
  'desktop/keyboard',
  'desktop/menu',
  'desktop/actions',
  'desktop/capture',
  'desktop/bindings',
  'desktop/launcher',
  'desktop/errors',
  'diagnostics/recovery',
  'desktop/rules',
  'desktop/persistence',
  'desktop/workspaces',
  'desktop/workspace-menu',
  'desktop/workspace-grid',
  'desktop/workspace-slide',
  'desktop/workspace-cube',
  'desktop/monitors',
  'desktop/placement-memory',
  'desktop/arrange',
  'desktop/adoption',
  'desktop/window-capture',
  'desktop/window-size',
  'desktop/pacing',
  'desktop/scale',
  'desktop/backdrop',
  'desktop/manager',
  'desktop/accessibility',
}

test('the shipped desktop runs these entries in this order', function()
  local ids: { string } = {}
  for _, entry in desktop.compose() do
    table.insert(ids, entry.id)
  end
  expect.equal(table.concat(ids, '\n'), table.concat(ENTRIES, '\n'), 'the entry ids')
end)

test('capture: the wrist menu asks for capture and ends it, and each change is announced', function()
  local f = physical.boot { captured = false }
  local requests = f.native.events.capture.requests
  physical.act(f, 'desktop/capture/toggle')
  expect.equal(table.concat(requests, ' '), 'start', 'the action asks the native layer to start')
  physical.notices(f)
  f.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  expect.truthy(
    string.find(physical.notices(f), 'Super+Shift+Escape', 1, true),
    'the start names the chord that ends it'
  )
  physical.act(f, 'desktop/capture/toggle')
  expect.equal(table.concat(requests, ' '), 'start stop', 'and again to stop')
  f.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'locked' }
  expect.truthy(physical.notices(f) ~= '', 'an end that the user did not ask for is announced')
  physical.close(f)
end)

return test
