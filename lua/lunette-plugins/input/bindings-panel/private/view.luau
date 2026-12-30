-- The panel's content: a column for each group of bindings, and the status lines under them.

local vocabulary = require '@lunette-contracts/vocabulary'
local ui = require '@lunette-plugins/ui/react'
local content = require './content'

local view = {}

-- Lengths in multiples of the text size, so that the columns fit their text at every text scale. A column holds the
-- longest shipped title beside the longest shipped input.
local TITLE = 12.5
local INPUT = 10.4

-- `capturing` is whether capture is on or a start waits.
export type Status = { read capture: string, read keys: string, read capturing: boolean }

export type Props = {
  -- What the bindings shown are for, beside the title.
  read detail: vocabulary.Store<string>,
  read columns: { read [number]: vocabulary.Store<content.Group> },
  -- The light of each line of each column, for as many lines as the columns keep room for.
  read lights: { read [number]: { read [number]: vocabulary.Store<Light> } },
  read status: vocabulary.Store<Status>,
  -- The lines that every column keeps room for.
  read height: vocabulary.Store<number>,
  -- The theme's text size in metres.
  read size: vocabulary.Store<number>,
  -- Starts host input capture while it is off, and ends it or a waiting start otherwise.
  read toggleCapture: () -> (),
  read close: () -> (),
}

-- Which parts of a line light up, because the user is using its input or another input of its action.
export type Light = 'none' | 'title' | 'both'

type LineProps = { read line: content.Line?, read light: vocabulary.Store<Light>, read size: number }

-- One line, which renders alone when its light changes.
local Line = ui.component('BindingsLine', function(props: LineProps): ui.Child
  local c = ui.useComponents()
  local light = ui.useStore(props.light)
  local line = props.line
  return c.Row {
    gap = 'md',
    align = 'baseline',
    c.Row {
      key = 'title',
      width = TITLE * props.size,
      shrink = 0,
      c.Text {
        key = 'text',
        text = if line and line.title then line.title else ' ',
        color = if light == 'none' then nil else 'accent',
        wrap = false,
        maxLines = 1,
      },
    },
    c.Row {
      key = 'input',
      width = INPUT * props.size,
      shrink = 0,
      c.Text {
        key = 'text',
        text = if line then line.input else ' ',
        style = 'value',
        color = if light == 'both' then 'accent' else 'muted',
        wrap = false,
      },
    },
  }
end)

type ColumnProps = {
  read group: vocabulary.Store<content.Group>,
  read lights: { read [number]: vocabulary.Store<Light> },
  read height: number,
  read size: number,
}

local Column = ui.component('BindingsColumn', function(props: ColumnProps): ui.Child
  local c = ui.useComponents()
  local group = ui.useStore(props.group)
  local lines: { ui.Child } = {}
  for index = 1, props.height do
    local line = group.lines[index]
    -- An empty line keeps its place, so the panel keeps its size when a view has fewer bindings.
    lines[index] = Line { key = tostring(index), line = line, light = props.lights[index], size = props.size }
  end
  return c.Column {
    gap = 'sm',
    c.Text { key = 'title', text = string.upper(group.title), style = 'section', color = 'muted' },
    c.Column { key = 'lines', gap = 'xs', lines },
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
    columns[index] =
      Column { key = tostring(index), group = group, lights = props.lights[index], height = height, size = size }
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
