-- A setting changed in a session is saved by the desktop and applies at the next start: whether a menu panel is open,
-- which monitors are mirrored, the theme mode, and where a grab drops a panel. The desktop starts once per Lua state,
-- so the cases share one start, and the start from a saved file is in `saved-settings-start`.
local testing = require '@testing'
local expect = testing.expect
local versionedFile = require '@lunette-plugins/storage/versioned-file'
local vrUi = require '@testing/vr-ui'
local savedState = require './support/saved-state'
local test = testing.suite()

local ACTIONS = {
  { action = 'desktop/accessibility', entry = 'desktop/accessibility', field = 'visible' },
  { action = 'desktop/manager/open', entry = 'desktop/manager', field = 'visible' },
  { action = 'desktop/backdrop/open', entry = 'desktop/backdrop', field = 'controlsVisible' },
}

local started: savedState.Started? = nil

local function desktopStart(): savedState.Started
  if started then
    return started
  end
  local native = testing.native()
  native.events.monitors = { native.newMonitor 'monitor-a', native.newMonitor 'monitor-b' }
  started = savedState.start(native, { 'saved-settings-panel' })
  return started
end

local function saved(native: testing.Native): { [string]: any }
  local loaded = versionedFile.parse(assert(native.events.files['settings.saved']), 'settings.saved', 1)
  assert(loaded.kind == 'data', 'the file parses')
  return loaded.data.entries
end

local function hiddenMonitors(native: testing.Native): string
  local entry = native.events.files['settings.saved'] and saved(native)['desktop/monitors']
  return table.concat(entry and entry.hidden or {}, ',')
end

test('each menu panel saves that it is open, and that it is closed again', function()
  local desktop = desktopStart()
  for _, case in ACTIONS do
    expect.equal(desktop.menus:invoke(case.action).kind, 'invoked', case.action)
    lovr.update(0.016)
    expect.equal(saved(desktop.native)[case.entry][case.field], true, `{case.entry} saves that it is open`)
  end
  for _, case in ACTIONS do
    expect.equal(desktop.menus:invoke(case.action).kind, 'invoked', case.action)
    lovr.update(0.016)
    local entry = saved(desktop.native)[case.entry]
    expect.equal(entry and entry[case.field], nil, `{case.entry} saves that it is closed, as configured`)
  end
end)

test(
  'turning a mirror off from the menu or closing it from its titlebar keeps it closed, and the menu reopens it',
  function()
    local desktop = desktopStart()
    local native, menus, mirrors = desktop.native, desktop.menus, desktop.mirrors
    local first, second = native.events.monitors[1], native.events.monitors[2]
    expect.truthy(mirrors:forSource(first) and mirrors:forSource(second), 'both monitors are mirrored')
    expect.equal(
      savedState.selected(menus, 'desktop/monitors/monitor-a'),
      true,
      'a mirrored monitor has a selected action'
    )

    expect.equal(menus:invoke('desktop/monitors/monitor-a').kind, 'invoked')
    lovr.update(0.016)
    expect.equal(mirrors:forSource(first), nil, 'the action closes the mirror')
    expect.equal(savedState.selected(menus, 'desktop/monitors/monitor-a'), false)
    expect.equal(hiddenMonitors(native), 'monitor-a', 'the closed mirror is saved as hidden')

    assert(mirrors:forSource(second)):close(desktop.owner)
    lovr.update(0.016)
    expect.equal(
      savedState.selected(menus, 'desktop/monitors/monitor-b'),
      false,
      'a titlebar close deselects the action'
    )
    expect.equal(hiddenMonitors(native), 'monitor-a,monitor-b', 'and saves the mirror as hidden')

    expect.equal(menus:invoke('desktop/monitors/monitor-a').kind, 'invoked')
    lovr.update(0.016)
    expect.truthy(mirrors:forSource(first), 'the action mirrors the monitor again')
    expect.equal(savedState.selected(menus, 'desktop/monitors/monitor-a'), true)
    expect.equal(hiddenMonitors(native), 'monitor-b', 'and it is no longer hidden')

    first.dead = true
    native.events.monitors = { second }
    lovr.update(0.016)
    lovr.update(0.016)
    expect.equal(
      savedState.selected(menus, 'desktop/monitors/monitor-a'),
      nil,
      'a monitor that is gone loses its action'
    )
    expect.equal(hiddenMonitors(native), 'monitor-b', 'unplugging does not hide a monitor')
  end
)

test('a theme mode and where a grab drops a panel are saved in the save directory', function()
  local desktop = desktopStart()
  local native, panel = desktop.native, desktop.panels['saved-settings-panel']
  expect.equal(desktop.theme:current().mode, 'dark', 'the configured mode applies')
  desktop.theme:setMode 'light'
  expect.equal(saved(native).theme.mode, 'light', 'the file holds the saved mode')

  -- The grip carries the panel half a metre to the right, and the panel rests there.
  local controls = vrUi.attach(native)
  local width, height = panel:size()
  local geometry = {
    pose = panel:pose(),
    width = width,
    height = height,
    logicalWidth = width,
    logicalHeight = height,
    visible = true,
  }
  controls:aim(geometry, width / 2, height / 2, 'right')
  controls:step()
  controls:button('right', 'grip', true)
  controls:step()
  for step = 1, 5 do
    controls:aim(geometry, width / 2 + 0.1 * step, height / 2, 'right')
    controls:step()
  end
  controls:button('right', 'grip', false)
  controls:step(1)
  local moved = vector.pack(panel:pose():getPosition())
  expect.near(moved.x, 0.5, 0.02, 'the grip carried the panel')
  local placements = saved(native)['desktop/placement-memory'].placements
  expect.equal(placements.format, 1, 'the file holds the placements format')
  local placement = placements.entries['saved-settings-panel']
  expect.near(placement.position.x, moved.x, 1e-6, 'the file holds where the panel was dropped')
  expect.near(placement.width, 0.3, 1e-6, 'and its width')
end)

test('the desktop shuts down and releases what it held', function()
  local desktop = desktopStart()
  local shutdown = testing.host.shutdown()
  expect.equal(#shutdown, 0, table.concat(shutdown, '\n'))
  desktop.native.assertResourcesReleased()
end)

return test
