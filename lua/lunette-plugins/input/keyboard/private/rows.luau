-- The arrangements a keyboard cycles. The first default is a 65% ANSI board with Escape in the grave key's place,
-- arrows at the bottom right, and a navigation column, and an Fn layer with the keys that do not fit. Legends come from
-- the seat keymap unless labelled.
local keyboard = require '@lunette-contracts/keyboard'
local keys = require '@lunette-contracts/keys'
local fullSize = require './full-size'
local symbols = require './symbols'

local rows = {}

local codes = keys.CODES

-- The name of the default board's Fn layer.
local FN = 'fn'

local BASE: { read [number]: keyboard.KeyRow } = {
  {
    { code = codes.escape, label = 'esc' },
    { code = codes.digit1 },
    { code = codes.digit2 },
    { code = codes.digit3 },
    { code = codes.digit4 },
    { code = codes.digit5 },
    { code = codes.digit6 },
    { code = codes.digit7 },
    { code = codes.digit8 },
    { code = codes.digit9 },
    { code = codes.digit0 },
    { code = codes.minus },
    { code = codes.equal },
    { code = codes.backspace, label = 'bksp', width = 2 },
    { code = codes.delete, label = 'del' },
  },
  {
    { code = codes.tab, label = 'tab', width = 1.5 },
    { code = codes.q },
    { code = codes.w },
    { code = codes.e },
    { code = codes.r },
    { code = codes.t },
    { code = codes.y },
    { code = codes.u },
    { code = codes.i },
    { code = codes.o },
    { code = codes.p },
    { code = codes.leftBrace },
    { code = codes.rightBrace },
    { code = codes.backslash, width = 1.5 },
    { code = codes.pageUp, label = 'pgup' },
  },
  {
    { code = codes.capsLock, label = 'caps', width = 1.75 },
    { code = codes.a },
    { code = codes.s },
    { code = codes.d },
    { code = codes.f },
    { code = codes.g },
    { code = codes.h },
    { code = codes.j },
    { code = codes.k },
    { code = codes.l },
    { code = codes.semicolon },
    { code = codes.apostrophe },
    { code = codes.enter, label = 'enter', width = 2.25 },
    { code = codes.pageDown, label = 'pgdn' },
  },
  {
    { code = codes.leftShift, label = 'shift', width = 2.25 },
    { code = codes.z },
    { code = codes.x },
    { code = codes.c },
    { code = codes.v },
    { code = codes.b },
    { code = codes.n },
    { code = codes.m },
    { code = codes.comma },
    { code = codes.dot },
    { code = codes.slash },
    { code = codes.rightShift, label = 'shift', width = 1.75 },
    { code = codes.up, label = '↑' },
    { code = codes['end'], label = 'end' },
  },
  {
    { code = codes.leftCtrl, label = 'ctrl', width = 1.25 },
    { code = codes.leftMeta, label = 'super', width = 1.25 },
    { code = codes.leftAlt, label = 'alt', width = 1.25 },
    { code = codes.space, label = 'space', width = 6.25 },
    { code = codes.rightAlt, label = 'altgr' },
    { action = { kind = 'layer', layer = FN }, label = 'fn' },
    { code = codes.rightCtrl, label = 'ctrl' },
    { code = codes.left, label = '←' },
    { code = codes.down, label = '↓' },
    { code = codes.right, label = '→' },
  },
}

-- What the Fn layer puts in place of a base key's code. The other keys keep their place and meaning.
local FN_KEYS: { [number]: { read code: number, read label: string? } } = {
  [codes.escape] = { code = codes.grave },
  [codes.digit1] = { code = codes.f1, label = 'F1' },
  [codes.digit2] = { code = codes.f2, label = 'F2' },
  [codes.digit3] = { code = codes.f3, label = 'F3' },
  [codes.digit4] = { code = codes.f4, label = 'F4' },
  [codes.digit5] = { code = codes.f5, label = 'F5' },
  [codes.digit6] = { code = codes.f6, label = 'F6' },
  [codes.digit7] = { code = codes.f7, label = 'F7' },
  [codes.digit8] = { code = codes.f8, label = 'F8' },
  [codes.digit9] = { code = codes.f9, label = 'F9' },
  [codes.digit0] = { code = codes.f10, label = 'F10' },
  [codes.minus] = { code = codes.f11, label = 'F11' },
  [codes.equal] = { code = codes.f12, label = 'F12' },
  [codes.delete] = { code = codes.insert, label = 'ins' },
  [codes.up] = { code = codes.pageUp, label = 'pgup' },
  [codes.down] = { code = codes.pageDown, label = 'pgdn' },
  [codes.left] = { code = codes.home, label = 'home' },
  [codes.right] = { code = codes['end'], label = 'end' },
}

local function fnKey(key: keyboard.Key): keyboard.Key
  local action = key.action
  if action and action.kind == 'layer' then
    return { action = { kind = 'layer', layer = 'base' }, label = key.label, width = key.width }
  end
  local replacement = if key.code then FN_KEYS[key.code] else nil
  if not replacement then
    return key
  end
  return { code = replacement.code, label = replacement.label, width = key.width }
end

local function fnRows(): { keyboard.KeyRow }
  local result: { keyboard.KeyRow } = {}
  for index, row in BASE do
    local made: { keyboard.Key } = {}
    for column, key in row do
      made[column] = fnKey(key)
    end
    result[index] = made
  end
  return result
end

export type Board = {
  read name: string,
  read rows: { read [number]: keyboard.KeyRow },
  read layers: { read [string]: { read [number]: keyboard.KeyRow } },
}

-- An arrangement as a configuration gives it, whose layers are optional.
export type Given = {
  read name: string,
  read rows: { read [number]: keyboard.KeyRow },
  read layers: { read [string]: { read [number]: keyboard.KeyRow } }?,
}

-- The arrangements the arrangement button cycles when a configuration gives none, in order.
function rows.defaults(): { Board }
  return {
    { name = '65%', rows = BASE, layers = { [FN] = fnRows() } },
    { name = 'Full size', rows = fullSize.rows, layers = {} },
    { name = 'Symbols', rows = symbols.rows, layers = {} },
  }
end

-- The arrangements a configuration describes, or the defaults when it gives none.
function rows.arrangements(given: { read [number]: Given }?): { Board }
  if not given then
    return rows.defaults()
  end
  local result: { Board } = {}
  for index, arrangement in given do
    result[index] = { name = arrangement.name, rows = arrangement.rows, layers = arrangement.layers or {} }
  end
  return result
end

return rows
