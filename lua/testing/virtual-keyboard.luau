-- Addresses the keys of a built-in virtual keyboard, which are nodes of its UI host panel.

local lunette = require '@lunette'
local uiHost = require '@lunette-contracts/ui-host'
local vrUi = require '@testing/vr-ui'

local virtualKeyboard = {}

-- The panel name of the desktop's shared keyboard.
virtualKeyboard.PANEL = 'desktop/keyboard'

-- More rows and columns than any keyboard a test builds.
local ROWS, COLUMNS = 10, 24

-- The live keys of the visible layer, in row order.
function virtualKeyboard.keys(panel: uiHost.Panel): { uiHost.Node }
  local result: { uiHost.Node } = {}
  for row = 1, ROWS do
    for column = 1, COLUMNS do
      local node = panel:find(`body/keys/{row}-{column}`)
      if node then
        result[#result + 1] = node
      end
    end
  end
  return result
end

-- The first key that an evdev code, a key name, or a legend describes.
function virtualKeyboard.find(panel: uiHost.Panel, wanted: number | string): uiHost.Node?
  local code = if type(wanted) == 'number' then wanted else (lunette.keyCodes() :: any)[wanted]
  for _, node in virtualKeyboard.keys(panel) do
    if node.props.legend == wanted or (code ~= nil and node.props.code == code) then
      return node
    end
  end
  return nil
end

function virtualKeyboard.key(panel: uiHost.Panel, wanted: number | string): uiHost.Node
  return assert(virtualKeyboard.find(panel, wanted), `the keyboard has no key {wanted}`)
end

-- Aims the hand's ray at the key and presses the trigger, leaving it held.
function virtualKeyboard.press(
  fixture: vrUi.Fixture,
  panel: uiHost.Panel,
  wanted: number | string,
  hand: vrUi.Hand?
): ()
  local node = virtualKeyboard.key(panel, wanted)
  local which = hand or 'left'
  fixture:button(which, 'trigger', false)
  fixture:aim(
    { pose = node:pose(), width = 1, height = 1, logicalWidth = 1, logicalHeight = 1, visible = true },
    0.5,
    0.5,
    which
  )
  fixture:step()
  fixture:button(which, 'trigger', true)
  fixture:step()
end

-- Releases the hand's trigger.
function virtualKeyboard.release(fixture: vrUi.Fixture, hand: vrUi.Hand?): ()
  fixture:button(hand or 'left', 'trigger', false)
  fixture:step()
end

-- Presses and releases the trigger with the ray on the key, then commits the result.
function virtualKeyboard.click(
  fixture: vrUi.Fixture,
  panel: uiHost.Panel,
  wanted: number | string,
  hand: vrUi.Hand?
): ()
  local node = virtualKeyboard.key(panel, wanted)
  fixture:click(
    { pose = node:pose(), width = 1, height = 1, logicalWidth = 1, logicalHeight = 1, visible = true },
    0.5,
    0.5,
    hand or 'left'
  )
  fixture:step()
end

return virtualKeyboard
