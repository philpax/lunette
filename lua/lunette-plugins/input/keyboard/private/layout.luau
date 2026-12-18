-- Computes key positions and legends from rows.
local lunette = require '@lunette'
local keyboard = require '@lunette-contracts/keyboard'

local layout = {}

export type Key = keyboard.Key
export type KeyRow = keyboard.KeyRow

-- A key in its place. Positions and sizes are in key units from the rows' top-left corner, with `y` downward.
export type PlacedKey = {
  -- The key's row and column, which name its node. A layer's key in the same place takes over the node.
  read id: string,
  read source: Key,
  read x: number,
  read y: number,
  read width: number,
  read height: number,
}

-- Rows advance by their shortest key height, or one unit when empty.
local function advanceOf(row: KeyRow): number
  local shortest: number? = nil
  for _, entry in row do
    local height = entry.height or 1
    if not shortest or height < shortest then
      shortest = height
    end
  end
  return shortest or 1
end

-- The keys of the rows, without their spacers.
function layout.keysOf(rows: { read [number]: KeyRow }): { PlacedKey }
  local keys: { PlacedKey } = {}
  local y = 0
  for rowIndex, row in rows do
    local x = 0
    for column, entry in row do
      x += entry.x or 0
      local width = entry.width or 1
      if entry.code ~= nil or entry.action ~= nil then
        keys[#keys + 1] = {
          id = `{rowIndex}-{column}`,
          source = entry,
          x = x,
          y = y,
          width = width,
          height = entry.height or 1,
        }
      end
      x += width
    end
    y += advanceOf(row)
  end
  return keys
end

-- The width and height the rows take, in key units, with their spacers.
function layout.extentOf(rows: { read [number]: KeyRow }): (number, number)
  local widest, lowest, y = 0, 0, 0
  for _, row in rows do
    local x = 0
    for _, entry in row do
      x += (entry.x or 0) + (entry.width or 1)
      lowest = math.max(lowest, y + (entry.height or 1))
    end
    widest = math.max(widest, x)
    y += advanceOf(row)
  end
  return widest, math.max(lowest, y)
end

-- The modifiers that choose a character. Control, Alt, and Super make a key a command, for which a keymap answers a
-- control character or nothing, so a legend ignores them.
local LEGEND_MODIFIERS: { [lunette.ModifierName]: boolean } =
  { shift = true, capsLock = true, numLock = true, mod5 = true }

-- The marks of dead keys, which start an accent rather than type a character, as a printed key shows them. Keysym
-- values are XKB's.
local DEAD_KEYS: { [number]: string } = {
  [0xfe50] = '`',
  [0xfe51] = '´',
  [0xfe52] = '^',
  [0xfe53] = '~',
  [0xfe54] = '¯',
  [0xfe55] = '˘',
  [0xfe56] = '˙',
  [0xfe57] = '¨',
  [0xfe58] = '˚',
  [0xfe59] = '˝',
  [0xfe5a] = 'ˇ',
  [0xfe5b] = '¸',
  [0xfe5c] = '˛',
}

function layout.legendFor(entry: Key, seat: lunette.Seat?, modifiers: { read [number]: lunette.ModifierName }): string
  if entry.label then
    return entry.label
  end
  local action = entry.action
  if action then
    if action.kind == 'layer' then
      return action.layer
    elseif action.kind == 'text' then
      return action.text
    elseif action.kind == 'custom' then
      return action.name
    elseif action.kind == 'chord' then
      return layout.legendFor({ code = action.code }, seat, action.modifiers)
    end
    return action.kind
  end
  local code = entry.code
  if not seat or not code then
    return ''
  end
  local held: { lunette.ModifierName } = {}
  for _, name in modifiers do
    if LEGEND_MODIFIERS[name] then
      held[#held + 1] = name
    end
  end
  local text = seat:characterFor(code, held)
  if text and text ~= '' then
    return text
  end
  local symbol = seat:symbolFor(code, held)
  if not symbol then
    return ''
  end
  return DEAD_KEYS[symbol] or string.format('0x%x', symbol)
end

return layout
