-- Chooses which mouse and keyboard bindings the panel shows, and puts them into columns by what they do: each action once,
-- with every input that does it. While the user moves, rotates, or otherwise manipulates a panel with the mouse or the
-- keyboard, those are the bindings that act on the manipulation; otherwise they are the bindings that start one, work on a
-- panel, or work on the session.

local bindings = require '@lunette-contracts/bindings'
local notation = require './notation'

local content = {}

-- The columns of every view.
content.COLUMNS = 2

-- One line of a column. The first line of an action has its title, and each further input a line without one.
export type Line = {
  read title: string?,
  read input: string,
  -- The action that the line belongs to, and the inputs that its text stands for.
  read action: string,
  read inputs: { bindings.Input },
}
export type Group = { read id: string, read title: string, read lines: { read [number]: Line } }
export type View = {
  -- What the view is for, beside the panel's title, or an empty string.
  read detail: string,
  read groups: { read [number]: Group },
}

-- The contexts of a manipulation. Those that a deliberate grab or key chord holds are certain as soon as they are active.
-- The others are also active for a wheel notch or a nudge, which is over before its bindings could be read.
content.CERTAIN = table.freeze { 'keyboard-manipulation', 'grab', 'payload' } :: { bindings.Context }
content.PASSING = table.freeze { 'key-routing', 'session' } :: { bindings.Context }

local function held(listed: bindings.Listed): boolean
  local described = listed.keyboardMouse
  local input = if described then described.inputs[1] else nil
  local gestures = if input then input.gestures else nil
  return gestures ~= nil and #gestures == 1 and gestures[1] == 'hold'
end

-- The bindings a user can act on in a running session: neither refused nor limited to the simulator or safe mode.
local function usable(listed: bindings.Listed): boolean
  return listed.refused == nil and listed.availability == nil and listed.keyboardMouse ~= nil
end

type Column = {
  read id: string,
  read title: string,
  read takes: (listed: bindings.Listed) -> boolean,
}

-- The first column that takes a binding shows it.
local GENERAL: { Column } = {
  {
    id = 'panels',
    title = 'Panels',
    takes = function(listed: bindings.Listed): boolean
      return listed.subject == 'panel'
    end,
  },
  {
    id = 'session',
    title = 'Cursor and session',
    -- A modifier held on its own shows in every chord that uses it.
    takes = function(listed: bindings.Listed): boolean
      return not held(listed)
    end,
  },
}

local MANIPULATION: { Column } = {
  {
    id = 'actions',
    title = 'Press',
    takes = function(listed: bindings.Listed): boolean
      return not held(listed)
    end,
  },
  {
    id = 'hold',
    title = 'Hold',
    takes = function(_listed: bindings.Listed): boolean
      return true
    end,
  },
}

type Action = { read title: string, read mouse: { notation.Named }, read keys: { notation.Named }, read place: number }

-- The lines of a column's actions. Those with the most inputs come first, because they are the ones that users reach for
-- in different ways, and the others keep the order in which plugins registered them.
local function linesOf(actions: { Action }): { Line }
  table.sort(actions, function(first: Action, second: Action): boolean
    local many, few = #first.mouse + #first.keys, #second.mouse + #second.keys
    if many ~= few then
      return many > few
    end
    return first.place < second.place
  end)
  local lines: { Line } = {}
  for _, action in actions do
    local title: string? = action.title
    for _, inputs in { action.mouse, action.keys } do
      for _, named in inputs do
        lines[#lines + 1] = { title = title, input = named.text, action = action.title, inputs = named.inputs }
        title = nil
      end
    end
  end
  return lines
end

-- Inputs that read alike share a line.
local function join(inputs: { notation.Named }, more: { notation.Named }): ()
  for _, named in more do
    local same: notation.Named? = nil
    for _, other in inputs do
      same = if other.text == named.text then other else same
    end
    if same then
      table.move(named.inputs, 1, #named.inputs, #same.inputs + 1, same.inputs)
    else
      table.insert(inputs, named)
    end
  end
end

-- Bindings with one title in one column are one action.
local function grouped(listing: bindings.Listing, columns: { Column }, shown: (bindings.Context) -> boolean): { Group }
  local found: { { Action } } = {}
  local named: { { [string]: Action } } = {}
  for index in columns do
    found[index], named[index] = {}, {}
  end
  for _, listed in listing.bindings do
    local described = listed.keyboardMouse
    if described and usable(listed) and shown(listed.context) then
      for index, column in columns do
        if column.takes(listed) then
          local actions = found[index]
          local action = named[index][listed.title]
          if not action then
            action = { title = listed.title, mouse = {}, keys = {}, place = #actions }
            named[index][listed.title] = action
            actions[#actions + 1] = action
          end
          join(action.mouse, notation.list(described, listing.modifier, 'mouse'))
          join(action.keys, notation.list(described, listing.modifier, 'key'))
          break
        end
      end
    end
  end
  local groups: { Group } = {}
  for index, column in columns do
    groups[index] = { id = column.id, title = column.title, lines = linesOf(found[index]) }
  end
  return groups
end

function content.general(listing: bindings.Listing): View
  return {
    detail = '',
    groups = grouped(listing, GENERAL, function(context: bindings.Context): boolean
      return context == 'always' or context == 'selection'
    end),
  }
end

-- `entered` answers whether a context is active for the mouse and keyboard.
function content.manipulation(listing: bindings.Listing, entered: (bindings.Context) -> boolean): View
  return {
    detail = 'While moving a panel',
    groups = grouped(listing, MANIPULATION, function(context: bindings.Context): boolean
      return (table.find(content.CERTAIN, context) ~= nil or table.find(content.PASSING, context) ~= nil)
        and entered(context)
    end),
  }
end

-- The lines of the longest column, which the panel keeps room for in every view, so that it does not change size.
function content.height(view: View): number
  local longest = 0
  for _, group in view.groups do
    longest = math.max(longest, #group.lines)
  end
  return longest
end

return content
