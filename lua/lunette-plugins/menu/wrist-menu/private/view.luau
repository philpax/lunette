-- The wrist menu's content: the gauntlet that stays on the wrist, with the shortcuts, the button that opens the list,
-- and the time and date; the battery meters that hang from it; and the list, with a header showing the
-- time and the registered actions.
local ui = require '@lunette-plugins/ui/react'
local uiHost = require '@lunette-contracts/ui-host'
local menu = require '@lunette-contracts/menu'
local battery = require './battery'
local kinds = require './kinds'
local rows = require './rows'

local view = {}

-- The least height of a standard button, in metres.
local BUTTON_HEIGHT = 0.03

export type GauntletProps = {
  read opened: ui.Store<boolean>,
  read snapshot: ui.Store<rows.Snapshot>,
  -- The local time of day, as hh:mm:ss.
  read time: ui.Store<string>,
  -- The local date, as a short weekday, day, and month.
  read date: ui.Store<string>,
  read kinds: kinds.Constructors,
  -- Action ids shown as buttons above the menu button, left to right.
  read shortcuts: { read [number]: string },
  -- The configured button size in metres. The menu button is a square half this wide.
  read size: number,
  -- Opens the list when it is closed and closes it when it is open.
  read toggle: () -> (),
  read shortcut: (menu.Descriptor) -> (),
}

export type BatteriesProps = {
  -- The devices that report a battery.
  read batteries: ui.Store<{ battery.Reading }>,
  read kinds: kinds.Constructors,
  -- The configured button size in metres. A meter is at least a quarter this wide.
  read size: number,
}

export type ListProps = {
  read snapshot: ui.Store<rows.Snapshot>,
  read time: ui.Store<string>,
  read width: number,
  read height: number,
  read close: () -> (),
  read invoke: (menu.Descriptor) -> (),
}

-- The registered actions among the shortcut ids, in their order.
local function shortcutActions(ids: { read [number]: string }, snapshot: rows.Snapshot): { menu.Descriptor }
  local found: { menu.Descriptor } = {}
  for _, id in ids do
    for _, descriptor in snapshot do
      if descriptor.id == id then
        table.insert(found, descriptor)
        break
      end
    end
  end
  return found
end

view.Gauntlet = ui.component('WristGauntlet', function(props: GauntletProps): ui.Child
  local c = ui.useComponents()
  local opened = ui.useStore(props.opened)
  local snapshot = ui.useStore(props.snapshot)
  local time = ui.useStore(props.time)
  local date = ui.useStore(props.date)
  local shortcuts = shortcutActions(props.shortcuts, snapshot)
  -- The shortcuts above and the clock below are equally tall, so the menu button sits between them at the panel's
  -- centre, which is the wrist point. The shortcut row keeps its height when it is empty.
  local band = math.max(props.size / 4, BUTTON_HEIGHT)
  return c.Panel {
    -- Shortcuts that need more room widen the gauntlet.
    minWidth = props.size / 2,
    padding = 'xs',
    gap = 'xs',
    c.Row {
      key = 'shortcuts',
      height = band,
      gap = 'xs',
      ui.map(shortcuts, function(descriptor: menu.Descriptor): ui.Child
        local icon = descriptor.icon
        -- A selected action's icon draws in the accent.
        return c.Button {
          key = uiHost.keyOf(descriptor.id),
          label = descriptor.label,
          icon = if icon then { kind = 'svg', data = icon } else nil,
          active = descriptor.selected,
          disabled = not descriptor.enabled,
          disabledReason = descriptor.disabledReason,
          grow = 1,
          onActivate = function(): ()
            props.shortcut(descriptor)
          end,
        }
      end),
    },
    c.Column {
      height = props.size / 2,
      c.Button {
        key = 'open',
        label = 'Menu',
        variant = if opened then 'selected' else nil,
        grow = 1,
        onActivate = props.toggle,
      },
    },
    c.Column {
      height = band,
      justify = 'center',
      props.kinds.Time { key = 'time', text = time },
      props.kinds.Date { key = 'date', text = date },
    },
  }
end)

-- The battery meters, side by side with nothing behind them.
view.Batteries = ui.component('WristBatteries', function(props: BatteriesProps): ui.Child
  local c = ui.useComponents()
  local batteries = ui.useStore(props.batteries)
  return c.Row {
    gap = 'sm',
    ui.map(batteries, function(reading: battery.Reading): ui.Child
      return props.kinds.Meter {
        key = reading.name,
        level = reading.level,
        color = battery.color(reading),
        width = props.size / 4,
        height = props.size / 8,
        c.Text { key = 'text', text = battery.text(reading), style = 'readout', wrap = false },
      }
    end),
  }
end)

view.List = ui.component('WristMenuList', function(props: ListProps): ui.Child
  local c = ui.useComponents()
  local snapshot = ui.useStore(props.snapshot)
  local time = ui.useStore(props.time)
  local list = rows.rows(snapshot)
  return c.Panel {
    width = props.width,
    height = props.height,
    title = 'Menu',
    detail = time,
    onClose = props.close,
    -- The scroll box sits directly in the panel, so it shrinks to the space below the header rather than growing
    -- the panel to fit every row.
    c.ScrollView {
      grow = 1,
      c.Column {
        padding = 'md',
        if #list == 0
          then c.Text { key = 'empty', text = 'No actions are registered.', style = 'caption', color = 'muted' }
          else c.List {
            key = 'actions',
            ui.map(list, function(row: rows.Row): ui.Child
              if row.kind == 'group' then
                return c.Text {
                  key = row.key,
                  text = string.upper(row.title),
                  style = 'section',
                  color = 'muted',
                }
              end
              local descriptor = row.descriptor
              return c.ListRow {
                key = row.key,
                title = row.title,
                trailing = row.trailing,
                selected = descriptor.selected,
                disabledReason = descriptor.disabledReason,
                onActivate = if descriptor.enabled
                  then function(): ()
                    props.invoke(descriptor)
                  end
                  else nil,
              }
            end),
          },
      },
    },
  }
end)

return view
