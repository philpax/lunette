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

export type Props = {
  read keys: ui.Store<{ read [number]: ShownKey }>,
  read kinds: kinds.Constructors,
  -- The space the keys take, in key units, which every layer shares.
  read columns: number,
  read rows: number,
  -- Metres.
  read keyUnit: number,
  read gap: number,
  read legendSize: number,
  read press: (ShownKey) -> (),
  read release: (ShownKey) -> (),
  read close: () -> (),
}

view.Keyboard = ui.component('Keyboard', function(props: Props): ui.Child
  local c = ui.useComponents()
  local shown = ui.useStore(props.keys)
  local unit, gap = props.keyUnit, props.gap
  return c.Panel {
    title = 'Keyboard',
    onClose = props.close,
    c.Body {
      key = 'body',
      padding = 'md',
      props.kinds.Keys {
        key = 'keys',
        width = props.columns * unit,
        height = props.rows * unit,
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
