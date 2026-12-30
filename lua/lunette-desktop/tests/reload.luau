-- Reloading from the wrist menu releases each previous resource generation, and the reloaded desktop keeps working.
local testing = require '@testing'
local expect = testing.expect
local vrUi = require '@testing/vr-ui'
local wristMenu = require '@testing/wrist-menu'
local generations = require './support/generations'

local test = testing.suite()

test('the reload action withdraws the previous desktop and the next one still takes controller input', function()
  local native = testing.native()
  local events, emit, newWindow = native.events, native.emit, native.newWindow
  testing.host.useConfiguration 'lua/lunette-desktop/tests/support/vr-reload'
  require 'main'
  lovr.load()
  events.windows = { newWindow(1), newWindow(2, 'firefox') }
  for _, window in ipairs(events.windows) do
    emit('onWindowOpened', { window = window })
  end
  lovr.update(0.016)

  local started = assert(_G.vrReloadControls)
  local side = started.workspaces:create().id
  started.workspaces:assign(assert(started.registry:forSource(events.windows[2])), side)
  started.workspaces:pin(assert(started.registry:forSource(events.windows[1])))
  local startupProcesses = generations.programs(events.spawned)
  local fixture = vrUi.attach(native)
  fixture:pose('left', lovr.math.newMat4():translate(0, 1.2, -0.5))
  fixture:tracked('left', true)
  for reload = 1, 2 do
    local controls = assert(_G.vrReloadControls, 'the composition observer is active')
    local currentHost, panels = controls.host, controls.panels
    fixture:step()
    wristMenu.open(fixture, panels)
    events.logs = {}
    panels:click(fixture, wristMenu.LIST, wristMenu.row 'desktop/reload')
    expect.falsy(
      pcall(function(): typeof(require('@lunette-contracts/inspection').snapshot {})
        return currentHost:inspect()
      end),
      'reload withdraws the previous UI generation'
    )
    expect.equal(#events.logs, 0, 'reload ' .. reload .. ' failed: ' .. tostring(events.logs[1] and events.logs[1][1]))
    generations.expectReleased(native, startupProcesses, 'reload ' .. reload)
    local reloaded = assert(_G.vrReloadControls)
    local first = assert(reloaded.registry:forSource(events.windows[1]))
    local second = assert(reloaded.registry:forSource(events.windows[2]))
    expect.truthy(reloaded.workspaces:isPinned(first), 'the pin survives source reload')
    expect.truthy(reloaded.workspaces:memberships(second)[side], 'membership survives source reload')
    lovr.update(0.016)
    expect.equal(lovr.draw(events.pass), false, 'reload ' .. reload .. ' draws')
  end

  -- After the reloads the right beam still presses the panel in front, and text reaches it.
  fixture:pose('left', lovr.math.newMat4():translate(-5, 1.5, 0))
  fixture:pose('right', lovr.math.newMat4():translate(0, 1.5, 0))
  fixture:step()
  fixture:button('right', 'trigger', true)
  fixture:step()
  fixture:button('right', 'trigger', false)
  fixture:step()
  local right = assert(generations.rightSeat(native), 'the right laser holds a live seat after the reloads')
  expect.equal(right.focus, events.windows[1].sink, 'the right laser focuses the window in front after the reloads')
  local typed = #events.input
  lovr.keypressed('q', 0, false)
  local reached = false
  for index = typed + 1, #events.input do
    local call = events.input[index]
    if call[#call] == right then
      reached = true
    end
  end
  expect.truthy(reached, 'a key reaches the focused window through the right seat after the reloads')

  expect.equal(lovr.quit(), false, 'quit does not veto')
  expect.equal(#testing.host.shutdown(), 0, 'the failures of the shutdown')
  native.assertResourcesReleased()
end)

return test
