-- What a board's keys do: the visible layer, held, latched, and locked modifiers, and what each press and release
-- sends.
local lunette = require '@lunette'
local focus = require '@lunette-contracts/focus'
local keyboard = require '@lunette-contracts/keyboard'
local layout = require './layout'
local rows = require './rows'
local view = require './view'

local board = {}

export type Options = {
  read layout: rows.Board,
  -- The layer shown first, which falls back to `base` when the layout has no such layer.
  read layer: string?,
  -- Runs when a key changes the layer.
  read layered: ((string) -> ())?,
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
  -- Presses a key, which the id names until its release.
  read press: (Board, string, keyboard.Key) -> (),
  read release: (Board, string) -> (),
  -- Reads the legends again when their keymap's seat or its layout has changed. A keyboard restored at the start is
  -- shown before the session has any seat, and a chosen keymap reaches the seat a frame or more after it is set.
  read follow: (Board) -> (),
  -- Releases every modifier and whatever the source holds.
  read clear: (Board) -> (),
  -- Releases everything as `clear` does, and shows another layout at its base layer.
  read arrange: (Board, rows.Board) -> (),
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
  local described = options.layout
  local layer = if options.layer and described.layers[options.layer] then options.layer else 'base'
  -- The seat and layout that gave the legends last read.
  local seatId: number? = nil
  local seatLayout: string? = nil
  local locks: { [lunette.ModifierName]: boolean } = {}
  for _, name in options.locks do
    locks[name] = true
  end
  local latched: { [lunette.ModifierName]: boolean } = {}
  local locked: { [lunette.ModifierName]: boolean } = {}
  -- Modifier keys that are down, and whether another key was pressed while each was. A modifier released without
  -- one is a tap, which latches or locks it; one that was used was only held.
  local down: { [lunette.ModifierName]: { used: boolean } } = {}
  -- The keys that are down, by id, so a release finds the key its press found even after the layer changes.
  local pressed: { [string]: keyboard.Key } = {}

  local function modifiers(): { lunette.ModifierName }
    local held: { lunette.ModifierName } = {}
    for _, name in lunette.modifierNames() do
      if latched[name] or locked[name] or down[name] then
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
    return modifier ~= nil and (latched[modifier] or locked[modifier] or down[modifier] ~= nil) == true
  end

  local function shown(): { view.ShownKey }
    local seat, held = source:keymapSeat(), modifiers()
    seatId = if seat then seat.id else nil
    seatLayout = if seat then seat.layout else nil
    local result: { view.ShownKey } = {}
    for _, place in layout.keysOf(if layer == 'base' then described.rows else described.layers[layer]) do
      result[#result + 1] = {
        place = place,
        legend = layout.legendFor(place.source, seat, held),
        held = isHeld(place.source),
      }
    end
    return result
  end

  -- Any other key uses the modifiers held down with it, and takes a latched modifier, whether or not a receiver
  -- consumes the key.
  local function use(): ()
    table.clear(latched)
    for _, state in down do
      state.used = true
    end
  end

  -- Holds a key down until its release, so the receiver repeats it.
  local function hold(code: number, held: { read [number]: lunette.ModifierName }): ()
    use()
    source:press { code = code, modifiers = held }
  end

  local function press(key: keyboard.Key): ()
    local code, action = key.code, key.action
    if code then
      local modifier = options.modifierKeys[code]
      if modifier then
        down[modifier] = { used = false }
      else
        hold(code, modifiers())
      end
    elseif not action then
      return
    elseif action.kind == 'hide' then
      options.hide()
    elseif action.kind == 'layer' then
      layer = action.layer
      if options.layered then
        options.layered(layer)
      end
    elseif action.kind == 'text' then
      use()
      source:text(action.text)
    elseif action.kind == 'chord' then
      hold(action.code, action.modifiers)
    end
  end

  local function release(key: keyboard.Key): ()
    local code, action = key.code, key.action
    local modifier = if code then options.modifierKeys[code] else nil
    if modifier then
      local state = down[modifier]
      down[modifier] = nil
      if state and not state.used then
        local set = if locks[modifier] then locked else latched
        set[modifier] = not set[modifier] or nil
      end
    elseif code then
      source:release(code)
    elseif action and action.kind == 'chord' then
      source:release(action.code)
    end
  end

  local function clear(): ()
    table.clear(latched)
    table.clear(locked)
    table.clear(down)
    table.clear(pressed)
    source:reset()
  end

  return {
    layer = function(_self: Board): string
      return layer
    end,
    shown = function(_self: Board): { view.ShownKey }
      return shown()
    end,
    press = function(_self: Board, id: string, key: keyboard.Key): ()
      local previous = pressed[id]
      if previous then
        release(previous)
      end
      pressed[id] = key
      press(key)
      options.changed(shown())
    end,
    release = function(_self: Board, id: string): ()
      local key = pressed[id]
      if key == nil then
        return
      end
      pressed[id] = nil
      release(key)
      options.changed(shown())
    end,
    follow = function(_self: Board): ()
      local seat = source:keymapSeat()
      if (if seat then seat.id else nil) ~= seatId or (if seat then seat.layout else nil) ~= seatLayout then
        options.changed(shown())
      end
    end,
    clear = function(_self: Board): ()
      clear()
      options.changed(shown())
    end,
    arrange = function(_self: Board, given: rows.Board): ()
      clear()
      described, layer = given, 'base'
      options.changed(shown())
    end,
  }
end

return board
