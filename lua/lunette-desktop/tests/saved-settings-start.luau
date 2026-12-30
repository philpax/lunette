-- Settings saved in an earlier session apply when the desktop starts: panels left open, monitors whose mirror was
-- closed, the theme mode, and where panels were left. The desktop starts once per Lua state, so the cases share one
-- start from one saved file, and the saving is in `saved-settings`.
local testing = require '@testing'
local expect = testing.expect
local versionedFile = require '@lunette-plugins/storage/versioned-file'
local savedState = require './support/saved-state'
local test = testing.suite()

local started: savedState.Started? = nil

local function desktopStart(): savedState.Started
  if started then
    return started
  end
  local native = testing.native()
  native.events.files['settings.saved'] = versionedFile.render({
    entries = {
      ['desktop/accessibility'] = { visible = true },
      ['desktop/manager'] = { visible = true },
      ['desktop/backdrop'] = { controlsVisible = true },
      ['desktop/monitors'] = { hidden = { 'monitor-a' } },
      theme = { mode = 'light' },
      -- The UI host saved placements before placement memory existed, so the later entry wins over it.
      ['ui-host'] = {
        placed = {
          ['saved-settings-panel'] = { position = vector.create(0.5, 1.2, -1), rotation = { 0, 0, 1, 0 } },
          ['remembered-panel'] = { position = vector.create(-0.5, 1.1, -1.2), rotation = { 0, 0, 1, 0 } },
        },
      },
      ['desktop/placement-memory'] = {
        placed = {
          ['remembered-panel'] = { position = vector.create(0.5, 1.2, -1), rotation = { 0, 0, 1, 0 }, width = 0.6 },
        },
      },
    },
  }, 1)
  native.events.monitors = { native.newMonitor 'monitor-a', native.newMonitor 'monitor-b' }
  started = savedState.start(native, { 'saved-settings-panel', 'remembered-panel' })
  return started
end

test('panels saved as open start open, with their menu actions selected', function()
  local desktop = desktopStart()
  for _, id in { 'desktop/accessibility', 'desktop/manager/open', 'desktop/backdrop/open' } do
    expect.equal(savedState.selected(desktop.menus, id), true, `{id} starts open`)
  end
end)

test('a hidden monitor starts unmirrored, and the others mirror as usual', function()
  local desktop = desktopStart()
  local first, second = desktop.native.events.monitors[1], desktop.native.events.monitors[2]
  expect.equal(desktop.mirrors:forSource(first), nil, 'the hidden monitor is not mirrored')
  expect.truthy(desktop.mirrors:forSource(second), 'the other monitor is')
  expect.equal(
    savedState.selected(desktop.menus, 'desktop/monitors/monitor-a'),
    false,
    'the hidden monitor has an action that is off'
  )
  expect.equal(savedState.selected(desktop.menus, 'desktop/monitors/monitor-b'), true)
end)

test('a saved theme mode and panel placement apply at the start', function()
  local desktop = desktopStart()
  expect.equal(desktop.theme:current().mode, 'light', 'the saved mode wins over the configured one')
  local position = vector.pack(desktop.panels['saved-settings-panel']:pose():getPosition())
  expect.near(position.x, 0.5, 1e-6, 'the panel opens where it was left, not at its owner pose')
  expect.near(position.z, -1, 1e-6)
end)

test('a panel opens where placement memory saved it, scaled to its saved width', function()
  local desktop = desktopStart()
  local opened = assert(desktop.panels['remembered-panel'])
  local position = vector.pack(opened:pose():getPosition())
  expect.near(position.x, 0.5, 1e-6, 'the panel opens where placement memory saved it')
  expect.near(position.z, -1, 1e-6)
  local remembered: number? = nil
  for _, surface in desktop.surfaces:all() do
    if surface.placementKey == 'remembered-panel' then
      remembered = surface.width
    end
  end
  expect.near(assert(remembered, 'the panel is a surface'), 0.6, 1e-6, 'the scale restores the width in the world')
  expect.near(opened:size(), 0.3, 1e-6, 'layout keeps the logical width')
end)

test('the desktop shuts down and releases what it held', function()
  local desktop = desktopStart()
  local shutdown = testing.host.shutdown()
  expect.equal(#shutdown, 0, table.concat(shutdown, '\n'))
  desktop.native.assertResourcesReleased()
end)

return test
