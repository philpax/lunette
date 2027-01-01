-- A list of items that typing filters: a text field above the items, and the rule that sends what the user types there.
local ui = require '@lunette-plugins/ui/react'
local plugin = require '@lunette-plugin'
local frame = require '@lunette-contracts/frame'
local keys = require '@lunette-contracts/keys'
local menu = require '@lunette-contracts/menu'
local uiHost = require '@lunette-contracts/ui-host'
local rows = require './rows'

local search = {}

-- Metres of each row, headings included, because the scroll view materialises rows of one height.
local ROW_HEIGHT = 0.038

export type Props = {
  read rows: { rows.ItemRow },
  -- What the user has typed.
  read query: ui.WritableStore<string>,
  read field: uiHost.Ref,
  read scroll: uiHost.Ref,
  -- A ref for the face of the row at an index.
  read face: (number) -> uiHost.Ref,
  read choose: (menu.ItemDescriptor) -> (),
  -- Runs when Escape leaves the field.
  read cancel: () -> (),
}

search.List = ui.component('MenuSearch', function(props: Props): ui.Child
  local c = ui.useComponents()
  local query = ui.useStore(props.query)
  local found = rows.matching(props.rows, query)
  local top = found[1]
  return c.Column {
    grow = 1,
    height = 0,
    gap = 'sm',
    c.TextField {
      key = 'filter',
      ref = props.field,
      value = query,
      placeholder = 'Type to search',
      onChange = function(text: string): ()
        props.query:set(text)
        local view = props.scroll.current
        if view and not view.dead then
          view:scrollTo(0)
        end
      end,
      onSubmit = function(_text: string): ()
        if query ~= '' and top and top.kind == 'item' then
          props.choose(top.item)
        end
      end,
      onCancel = function(_text: string): ()
        props.cancel()
      end,
    },
    if #found == 0
      then c.Text { key = 'nothing', text = 'Nothing matches.', style = 'caption', color = 'muted' }
      else nil,
    c.ScrollView {
      key = 'items',
      ref = props.scroll,
      grow = 1,
      count = #found,
      rowHeight = ROW_HEIGHT,
      renderItem = function(index: number): uiHost.Child
        local entry = found[index]
        if entry.kind == 'group' then
          -- Every row has one height, so a heading stands at the foot of its row, next to what it heads.
          return c.Column {
            key = entry.key,
            height = ROW_HEIGHT,
            justify = 'end',
            c.Text { key = 'heading', text = string.upper(entry.title), style = 'section', color = 'muted' },
          }
        end
        local item = entry.item
        return c.ListRow {
          key = entry.key,
          ref = props.face(index),
          title = entry.title,
          trailing = item.trailing,
          -- What Enter chooses.
          selected = query ~= '' and index == 1,
          onActivate = function(): ()
            props.choose(item)
          end,
        }
      end,
    },
  }
end)

export type TypingOptions = {
  read frames: frame.Service,
  read query: ui.WritableStore<string>,
  -- Whether what the user types goes to the list now, whatever has the keys.
  read takes: () -> boolean,
  -- The text field, or nil until it shows.
  read field: () -> uiHost.Node?,
  -- Runs when the user begins to type and no field shows, to show it.
  read begin: () -> (),
}

export type Typing = {
  -- Gives the field the keys as soon as it shows.
  read focus: () -> (),
  -- Forgets a focus that waits for the field.
  read forget: () -> (),
}

-- Sends what the user types to the list. The handlers run just before the keys are delivered, so the key that begins it
-- reaches the field too, and what is typed before the field shows is kept.
function search.typing(context: plugin.Context, options: TypingOptions): Typing
  local waiting = false
  options.frames:onKey(context, {
    phase = 'delivery',
    order = -100,
    run = function(event: frame.HostKeyEvent): boolean?
      if #event.key ~= 1 or event.isRepeat or keys.commandChord(event.modifiers) or not options.takes() then
        return nil
      end
      local node = options.field()
      if not node then
        waiting = true
        options.begin()
      elseif node.state.focused ~= true then
        node:focus()
      end
      return nil
    end,
  })
  options.frames:onText(context, {
    phase = 'delivery',
    order = -100,
    run = function(event: frame.HostTextEvent): boolean?
      if not waiting then
        return nil
      end
      options.query:set(options.query:get() .. event.text)
      return true
    end,
  })
  options.frames:onUpdate(context, {
    phase = 'scene',
    order = 3,
    run = function(_dt: number): ()
      local node = if waiting then options.field() else nil
      if node and node:focus() then
        waiting = false
      end
    end,
  })
  return table.freeze {
    focus = function(): ()
      waiting = true
    end,
    forget = function(): ()
      waiting = false
    end,
  }
end

return search
