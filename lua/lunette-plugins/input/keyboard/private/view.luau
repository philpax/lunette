-- The keyboard panel's content: the header, and the keys of the visible layer.
local ui = require '@lunette-plugins/ui/react'
local kinds = require './kinds'
local layout = require './layout'

local view = {}

export type ShownKey = {
  read place: layout.PlacedKey,
  read legend: string,
  -- Whether the key is an active modifier, or returns from the visible layer.
  read held: boolean,
}

-- The arrangement shown, and the space its keys take in key units, which every layer of it shares.
export type Shape = {
  read arrangement: string,
  -- The chosen keymap's name, when the keyboard chooses keymaps.
  read keymap: string?,
  read columns: number,
  read rows: number,
}

export type Props = {
  read keys: ui.Store<{ read [number]: ShownKey }>,
  read shape: ui.Store<Shape>,
  read kinds: kinds.Constructors,
  -- Metres.
  read keyUnit: number,
  read gap: number,
  read legendSize: number,
  read press: (ShownKey) -> (),
  read release: (ShownKey) -> (),
  read close: () -> (),
  -- The names of the arrangements to choose from, in order, and the choice of one.
  read arrangements: { read [number]: string },
  read arrange: (string) -> (),
  -- The names of the keymaps to choose from, in order, and the choice of one.
  read keymaps: { read [number]: string },
  read chooseKeymap: (string) -> (),
}

local function options(names: { read [number]: string }): { { id: string, label: string } }
  local result = {}
  for index, name in names do
    result[index] = { id = name, label = name }
  end
  return result
end

view.Keyboard = ui.component('Keyboard', function(props: Props): ui.Child
  local c = ui.useComponents()
  local shown = ui.useStore(props.keys)
  local shape = ui.useStore(props.shape)
  local unit, gap = props.keyUnit, props.gap
  return c.Panel {
    title = 'Keyboard',
    onClose = props.close,
    c.HeaderActions {
      if #props.arrangements > 1
        then c.Dropdown {
          key = 'arrangement',
          value = shape.arrangement,
          variant = 'band',
          options = options(props.arrangements),
          onChange = props.arrange,
        }
        else nil,
      if #props.keymaps > 1
        then c.Dropdown {
          key = 'keymap',
          value = shape.keymap,
          variant = 'band',
          options = options(props.keymaps),
          onChange = props.chooseKeymap,
        }
        else nil,
    },
    c.Body {
      key = 'body',
      padding = 'md',
      props.kinds.Keys {
        key = 'keys',
        width = shape.columns * unit,
        height = shape.rows * unit,
        ui.map(shown, function(entry: ShownKey): ui.Child
          local place = entry.place
          return props.kinds.Key {
            key = place.id,
            code = place.source.code,
            action = place.source.action,
            legend = entry.legend,
            held = entry.held,
            x = place.x * unit,
            y = place.y * unit,
            width = place.width * unit,
            height = place.height * unit,
            gap = gap,
            onPress = function(): ()
              props.press(entry)
            end,
            onRelease = function(): ()
              props.release(entry)
            end,
            props.kinds.Legend {
              text = entry.legend,
              held = entry.held,
              room = place.width * unit - gap,
              size = props.legendSize,
            },
          }
        end),
      },
    },
  }
end)

return view
