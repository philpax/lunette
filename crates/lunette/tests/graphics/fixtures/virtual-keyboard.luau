-- Renders the default virtual keyboard's layers in both theme modes, for review and as a check that each draws.

local lunette = require '@lunette'
local testing = require '@testing'
local focus = require '@lunette-contracts/focus'
local keyboardContract = require '@lunette-contracts/keyboard'
local theme = require '@lunette-contracts/theme'
local virtualKeyboard = require '@testing/virtual-keyboard'
local render = require './support/ui'

local expect = testing.expect
local test = testing.suite()

-- The unshifted US legends of the keys without a label, in place of the fake seat's keymap.
local PLAIN = {
  grave = '`',
  minus = '-',
  equal = '=',
  leftBrace = '[',
  rightBrace = ']',
  backslash = '\\',
  semicolon = ';',
  apostrophe = "'",
  comma = ',',
  dot = '.',
  slash = '/',
}

local function usSeat(): lunette.Seat
  local characters: { [number]: string } = {}
  for name, code in lunette.keyCodes() :: any do
    characters[code] = PLAIN[name] or (if #name == 1 then name else string.match(name, '^digit(%d)$'))
  end
  local seat = lunette.newSeat { name = 'us' };
  (seat :: any).characterFor = function(_self: any, code: number): string?
    return characters[code]
  end
  return seat
end

for _, mode in { 'dark', 'light' } do
  test(`the default keyboard renders its layers in {mode} mode`, function()
    local board: keyboardContract.Keyboard
    local scene = render.boot({
      require('@lunette-plugins/ui/standard').definition,
      require('@lunette-plugins/input/keyboard').definition,
    }, { theme.capability, keyboardContract.capability }, function(context: any)
      context:require(theme.capability):setMode(mode :: any)
      board = context:require(keyboardContract.capability):new(context)
      board.panel:setPose(lovr.math.newMat4())
      board:setVisible(true)
    end)
    local focused = assert(scene.fixture.session):observe(focus.capability)
    local function accept(): boolean
      return true
    end
    local seat = usSeat()
    local target = focused.service:register(focused.context, {
      kind = 'local',
      wantsKeyboard = true,
      keymapSeat = seat,
      receiver = { key = accept, text = accept },
    })
    target:focus()
    scene.fixture:step()
    local function snapshot(name: string): ()
      render.snapshot(
        `keyboard-{name}-{mode}`,
        render.render(scene, 1400, 640, vector.pack(0, -0.24, 0.84), vector.pack(0, 0, 0))
      )
    end
    expect.equal(virtualKeyboard.key(board.panel, 'q').props.legend, 'q', 'the keymap supplies the legends')
    snapshot 'base'
    -- The scene has no controller rays, so the keys are pressed through their own event.
    virtualKeyboard.key(board.panel, 'leftShift'):emit 'onPress'
    virtualKeyboard.key(board.panel, 'fn'):emit 'onPress'
    scene.fixture:step()
    expect.truthy(virtualKeyboard.find(board.panel, 'f1'), 'the Fn layer shows')
    snapshot 'fn'
    target:destroy()
    seat:destroy()
    scene.fixture:close()
  end)
end

return test
