-- What a board's keys do: the visible layer, latched and locked modifiers, and what each press sends.
local lunette = require '@lunette'
local focus = require '@lunette-contracts/focus'
local keyboard = require '@lunette-contracts/keyboard'
local layout = require './layout'
local rows = require './rows'
local view = require './view'

local board = {}

export type Options = {
  read layout: rows.Board,
  read modifierKeys: { read [number]: lunette.ModifierName },
  read locks: { read [number]: lunette.ModifierName },
  read source: focus.Source,
  read hide: () -> (),
  -- Receives the keys to show after each change.
  read changed: ({ view.ShownKey }) -> (),
}

export type Board = {
  read layer: (Board) -> string,
  read shown: (Board) -> { view.ShownKey },
  read press: (Board, keyboard.Key) -> (),
  -- Reads the legends again when their keymap's seat has changed. A keyboard restored at the start is shown before
  -- the session has any seat.
  read follow: (Board) -> (),
  -- Releases every modifier and whatever the source holds.
  read clear: (Board) -> (),
}

-- The space every layer fits in, so switching layers does not resize the board.
function board.extentOf(described: rows.Board): (number, number)
  local width, height = layout.extentOf(described.rows)
  for _, layer in described.layers do
    local layerWidth, layerHeight = layout.extentOf(layer)
    width, height = math.max(width, layerWidth), math.max(height, layerHeight)
  end
  return width, height
end

function board.new(options: Options): Board
  local source = options.source
  local layer = 'base'
  -- The seat whose keymap gave the legends last read.
  local seatId: number? = nil
  local locks: { [lunette.ModifierName]: boolean } = {}
  for _, name in options.locks do
    locks[name] = true
  end
  local latched: { [lunette.ModifierName]: boolean } = {}
  local locked: { [lunette.ModifierName]: boolean } = {}

  local function modifiers(): { lunette.ModifierName }
    local held: { lunette.ModifierName } = {}
    for _, name in lunette.modifierNames() do
      if latched[name] or locked[name] then
        held[#held + 1] = name
      end
    end
    return held
  end

  local function isHeld(key: keyboard.Key): boolean
    local action = key.action
    if action and action.kind == 'layer' then
      -- The key that leaves a layer stays lit while the layer shows, as the key that entered it would.
      return layer ~= 'base' and (action.layer == 'base' or action.layer == layer)
    end
    local modifier = if key.code then options.modifierKeys[key.code] else nil
    return modifier ~= nil and (latched[modifier] or locked[modifier]) == true
  end

  local function shown(): { view.ShownKey }
    local seat, held = source:keymapSeat(), modifiers()
    seatId = if seat then seat.id else nil
    local result: { view.ShownKey } = {}
    for _, place in layout.keysOf(if layer == 'base' then options.layout.rows else options.layout.layers[layer]) do
      result[#result + 1] = {
        place = place,
        legend = layout.legendFor(place.source, seat, held),
        held = isHeld(place.source),
      }
    end
    return result
  end

  -- A latched modifier lasts for one key, which takes it whether or not a receiver consumes the key.
  local function send(code: number, held: { read [number]: lunette.ModifierName }): ()
    table.clear(latched)
    source:key { code = code, modifiers = held, isRepeat = false }
  end

  local function press(key: keyboard.Key): ()
    local code, action = key.code, key.action
    if code then
      local modifier = options.modifierKeys[code]
      if modifier then
        local set = if locks[modifier] then locked else latched
        set[modifier] = not set[modifier] or nil
      else
        send(code, modifiers())
      end
    elseif not action then
      return
    elseif action.kind == 'hide' then
      options.hide()
    elseif action.kind == 'layer' then
      layer = action.layer
    elseif action.kind == 'text' then
      table.clear(latched)
      source:text(action.text)
    elseif action.kind == 'chord' then
      send(action.code, action.modifiers)
    end
  end

  return {
    layer = function(_self: Board): string
      return layer
    end,
    shown = function(_self: Board): { view.ShownKey }
      return shown()
    end,
    press = function(_self: Board, key: keyboard.Key): ()
      press(key)
      options.changed(shown())
    end,
    follow = function(_self: Board): ()
      local seat = source:keymapSeat()
      if (if seat then seat.id else nil) ~= seatId then
        options.changed(shown())
      end
    end,
    clear = function(_self: Board): ()
      table.clear(latched)
      table.clear(locked)
      source:reset()
      options.changed(shown())
    end,
  }
end

return board
