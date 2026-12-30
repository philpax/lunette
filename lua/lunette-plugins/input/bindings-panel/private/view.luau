-- The panel's content: a column for each group of bindings, and the status lines under them.

local vocabulary = require '@lunette-contracts/vocabulary'
local ui = require '@lunette-plugins/ui/react'
local content = require './content'

local view = {}

-- Lengths in multiples of the text size, so that the columns fit their text at every text scale. A column holds the
-- longest shipped input beside its title.
local COLUMN = 21.5
local INPUT = 10.4

-- `capturing` is whether capture is on or a start waits.
export type Status = { read capture: string, read keys: string, read capturing: boolean }

export type Props = {
  -- What the bindings shown are for, beside the title.
  read detail: vocabulary.Store<string>,
  read columns: { read [number]: vocabulary.Store<content.Group> },
  read status: vocabulary.Store<Status>,
  -- The rows that every column keeps room for.
  read height: vocabulary.Store<number>,
  -- The theme's text size in metres.
  read size: vocabulary.Store<number>,
  -- Starts host input capture while it is off, and ends it or a waiting start otherwise.
  read toggleCapture: () -> (),
  read close: () -> (),
}

type ColumnProps = { read group: vocabulary.Store<content.Group>, read height: number, read size: number }

local Column = ui.component('BindingsColumn', function(props: ColumnProps): ui.Child
  local c = ui.useComponents()
  local group = ui.useStore(props.group)
  local rows: { ui.Child } = {}
  for index = 1, props.height do
    local row = group.rows[index]
    -- An empty row keeps its line, so the panel keeps its size when a view has fewer bindings.
    rows[index] = c.Row {
      key = tostring(index),
      gap = 'md',
      align = 'baseline',
      c.Row {
        key = 'input',
        width = INPUT * props.size,
        shrink = 0,
        c.Text { key = 'text', text = if row then row.input else ' ', style = 'value', color = 'accent', wrap = false },
      },
      c.Text { key = 'title', text = if row then row.title else ' ', wrap = false, maxLines = 1 },
    }
  end
  return c.Column {
    width = COLUMN * props.size,
    gap = 'sm',
    c.Text { key = 'title', text = string.upper(group.title), style = 'section', color = 'muted' },
    c.Column { key = 'rows', gap = 'xs', rows },
  }
end)

local StatusLine = ui.component('BindingsStatus', function(props: { read status: vocabulary.Store<Status> }): ui.Child
  local c = ui.useComponents()
  local status = ui.useStore(props.status)
  return c.Row {
    gap = 'xl',
    justify = 'space-between',
    c.Text { key = 'capture', text = status.capture, style = 'label', wrap = false },
    c.Text { key = 'keys', text = status.keys, style = 'label', maxLines = 1, shrink = 1 },
  }
end)

type CaptureProps = { read status: vocabulary.Store<Status>, read toggle: () -> () }

local CaptureButton = ui.component('BindingsCapture', function(props: CaptureProps): ui.Child
  local c = ui.useComponents()
  local status = ui.useStore(props.status)
  return c.Button {
    label = 'Capture',
    variant = 'band',
    active = status.capturing,
    onActivate = props.toggle,
  }
end)

view.Panel = ui.component('BindingsPanel', function(props: Props): ui.Child
  local c = ui.useComponents()
  local detail = ui.useStore(props.detail)
  local height = ui.useStore(props.height)
  local size = ui.useStore(props.size)
  local columns: { ui.Child } = {}
  for index, group in props.columns do
    columns[index] = Column { key = tostring(index), group = group, height = height, size = size }
  end
  return c.Panel {
    title = 'Mouse and keyboard',
    detail = if detail ~= '' then detail else nil,
    onClose = props.close,
    c.HeaderActions {
      CaptureButton { key = 'capture', status = props.status, toggle = props.toggleCapture },
    },
    c.Body {
      key = 'body',
      c.Row { key = 'columns', gap = 'xl', align = 'start', columns },
      c.Separator { key = 'rule' },
      StatusLine { key = 'status', status = props.status },
    },
  }
end)

return view
