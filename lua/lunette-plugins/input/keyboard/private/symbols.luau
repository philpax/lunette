-- A symbols and number pad. Symbols are typed as text, so they do not depend on the keymap. Digits are keypad keys
-- sent with Num Lock, so they type digits in every keymap and repeat when held, and are labelled for that.
local keyboard = require '@lunette-contracts/keyboard'
local keys = require '@lunette-contracts/keys'

local codes = keys.CODES

local function symbol(text: string, x: number?): keyboard.Key
  return { action = { kind = 'text', text = text }, x = x }
end

local function digit(code: number, label: string, x: number?, width: number?): keyboard.Key
  return { action = { kind = 'chord', code = code, modifiers = { 'numLock' } }, label = label, x = x, width = width }
end

-- The space between the symbols and the number pad.
local SPLIT = 0.5

local ROWS: { read [number]: keyboard.KeyRow } = {
  {
    symbol '!',
    symbol '@',
    symbol '#',
    symbol '$',
    symbol '%',
    symbol '^',
    symbol '&',
    digit(codes.keypad7, '7', SPLIT),
    digit(codes.keypad8, '8'),
    digit(codes.keypad9, '9'),
    { code = codes.backspace, label = 'bksp', width = 1.5 },
  },
  {
    symbol '*',
    symbol '(',
    symbol ')',
    symbol '-',
    symbol '_',
    symbol '=',
    symbol '+',
    digit(codes.keypad4, '4', SPLIT),
    digit(codes.keypad5, '5'),
    digit(codes.keypad6, '6'),
    { code = codes.enter, label = 'enter', width = 1.5, height = 2 },
  },
  {
    symbol '[',
    symbol ']',
    symbol '{',
    symbol '}',
    symbol '\\',
    symbol '|',
    symbol '~',
    digit(codes.keypad1, '1', SPLIT),
    digit(codes.keypad2, '2'),
    digit(codes.keypad3, '3'),
  },
  {
    symbol '`',
    symbol ';',
    symbol ':',
    symbol "'",
    symbol '"',
    symbol '<',
    symbol '>',
    digit(codes.keypad0, '0', SPLIT, 2),
    digit(codes.keypadDot, '.'),
    { code = codes.tab, label = 'tab', width = 1.5 },
  },
}

return { rows = ROWS }
