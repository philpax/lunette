-- A split layout for the built-in keyboard, and a plugin that restyles its keys. The rows name evdev key positions, so
-- seat keymaps provide the legends.

local plugin = require '@lunette-plugin'
local keyboard = require '@lunette-plugins/input/keyboard'
local keyboardContract = require '@lunette-contracts/keyboard'
local keys = require '@lunette-contracts/keys'
local uiHost = require '@lunette-contracts/ui-host'

local codes = keys.CODES

-- The space between the halves, in key units.
local SPLIT = 1.5

local PRESSED = { 1, 0.8, 0.3, 1 }

-- The provider configuration checks each arrangement against the schema input type.
local letters: keyboard.Arrangement = {
  name = 'Split',
  rows = {
    {
      { code = codes.digit1 },
      { code = codes.digit2 },
      { code = codes.digit3 },
      { code = codes.digit4 },
      { code = codes.digit5 },
      { code = codes.digit6, x = SPLIT },
      { code = codes.digit7 },
      { code = codes.digit8 },
      { code = codes.digit9 },
      { code = codes.digit0 },
      { code = codes.backspace, label = 'bksp', width = 1.5 },
    },
    {
      { code = codes.q },
      { code = codes.w },
      { code = codes.e },
      { code = codes.r },
      { code = codes.t },
      { code = codes.y, x = SPLIT },
      { code = codes.u },
      { code = codes.i },
      { code = codes.o },
      { code = codes.p },
    },
    {
      { code = codes.a },
      { code = codes.s },
      { code = codes.d },
      { code = codes.f },
      { code = codes.g },
      { code = codes.h, x = SPLIT },
      { code = codes.j },
      { code = codes.k },
      { code = codes.l },
      { code = codes.enter, label = 'enter', width = 1.5 },
    },
    {
      { code = codes.leftShift, label = 'shift' },
      { code = codes.z },
      { code = codes.x },
      { code = codes.c },
      { code = codes.v },
      { code = codes.b, x = SPLIT },
      { code = codes.n },
      { code = codes.m },
      { code = codes.comma },
      { code = codes.dot },
    },
    {
      { action = { kind = 'layer', layer = 'numpad' }, label = '123' },
      { code = codes.leftCtrl, label = 'ctrl' },
      { code = codes.space, label = 'space', width = 3 },
      { code = codes.space, label = 'space', width = 3, x = SPLIT },
      { action = { kind = 'chord', code = codes.t, modifiers = { 'control', 'alt' } }, label = 'term' },
      { action = { kind = 'hide' } },
    },
  },
}

-- The two-row `+` key leaves a spacer in the following row.
local numpad: keyboard.Arrangement = {
  name = 'Numpad',
  rows = {
    {
      { code = codes.digit7 },
      { code = codes.digit8 },
      { code = codes.digit9 },
      { code = codes.minus },
    },
    {
      { code = codes.digit4 },
      { code = codes.digit5 },
      { code = codes.digit6 },
      { action = { kind = 'text', text = '+' }, height = 2 },
    },
    {
      { code = codes.digit1 },
      { code = codes.digit2 },
      { code = codes.digit3 },
      { width = 1 },
    },
    {
      { code = codes.digit0, width = 2 },
      { code = codes.dot },
      { code = codes.enter, label = 'ent' },
    },
    {
      { action = { kind = 'layer', layer = 'base' }, label = 'abc', width = 4 },
    },
  },
}

return {
  definition = keyboard.define {
    name = 'split-keyboard',
    arrangements = { { name = letters.name, rows = letters.rows, layers = { numpad = numpad.rows } } },
    keyUnit = 0.03,
  },
  -- Requiring the keyboard makes this plugin start after it, so this visual layers over the built-in one.
  style = plugin.consumer<<{}, {}>>({
    name = 'split-keyboard-style',
    requires = { uiHost.capability, keyboardContract.capability },
    init = function(context: plugin.Context): ()
      context:require(uiHost.capability):registerVisual(
        context,
        'keyboard/key',
        function(node: uiHost.Node, draw: uiHost.Draw, base: (uiHost.Node, uiHost.Draw) -> ()): ()
          if not node.state.pressed then
            base(node, draw)
            return
          end
          local gap, bounds, theme = node.props.gap, node.bounds, node.theme
          draw:box(
            { x = gap / 2, y = gap / 2, width = bounds.width - gap, height = bounds.height - gap },
            { fill = PRESSED, radius = theme.radii.control, side = theme.colors.side, edges = true }
          )
        end
      )
    end,
  }).definition,
}
