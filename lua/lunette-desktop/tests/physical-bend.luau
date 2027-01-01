-- The Settings popup on the shipped desktop while the panel that it belongs to bends in front of it.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local TITLEBAR, POPUP = 'desktop/decorations/window/1', 'header/band/settings/popup'

local f = physical.boot()
local panel = f.panels.window

local function dial(): uiHost.Node
  return assert(f.ui:node(TITLEBAR, POPUP .. '/body/bend/track'), 'the dial shows')
end

-- Moves the cursor onto the dial's rim, at an angle in degrees clockwise from its left.
local function turn(degrees: number): ()
  local track = dial()
  local radius, angle = track:panelBounds().width * 0.4, math.rad(degrees)
  local rim: any = {
    pose = function(): Mat4
      return track:pose():translate(-math.cos(angle) * radius, math.sin(angle) * radius, 0)
    end,
  }
  physical.over(f, rim)
end

test('a drag of the bend dial keeps the cursor while the panel bends in front of the popup', function()
  -- The notification that capture started ends, which would cover the popup.
  for _ = 1, 20 do
    physical.step(1)
  end
  -- At its usual size for its width, so that the popup is too, and hangs where the bent panel reaches in front of it.
  panel.source.width, panel.source.height = 1200, 600
  panel:setSize(1.6)
  physical.run(f, 10)
  f.ui:click(f.controls, TITLEBAR, 'header/band/settings')
  f.controls:tracked('right', false)
  physical.run(f, 10)
  turn(5)
  physical.button(f, 1, true)
  physical.step()
  local covered = 0
  for degrees = 10, 170, 10 do
    turn(degrees)
    local under = assert(f.interaction:under 'mouse', 'the cursor is on something')
    expect.truthy(under.panel ~= panel, `the popup keeps the cursor at {degrees} degrees`)
    local _, _, nearer = panel:raycast(vector.create(0, 1.5, 0), assert(f.cursor))
    covered += if nearer and nearer < assert(f.depth) then 1 else 0
  end
  physical.button(f, 1, false)
  physical.step()
  expect.truthy(covered > 0, 'although the panel is in front of it')
  expect.near(math.deg(panel.curve * panel.width / 2), 180, 1, 'and the dial bends the panel all the way')
  expect.equal(physical.received(f), '', 'whose content receives nothing')
end)

return test
