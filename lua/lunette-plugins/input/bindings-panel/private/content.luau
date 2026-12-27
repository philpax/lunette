-- Chooses which mouse and keyboard bindings the panel shows and groups them into columns. While the user moves, rotates,
-- or otherwise manipulates a panel with the mouse or the keyboard, those are the bindings that act on the manipulation;
-- otherwise they are the bindings that start one, work on a panel, or work on the session.

local bindings = require '@lunette-contracts/bindings'
local notation = require './notation'

local content = {}

-- The columns of every view.
content.COLUMNS = 3

export type Row = { read id: string, read input: string, read title: string }
export type Group = { read id: string, read title: string, read rows: { read [number]: Row } }
export type View = {
  -- What the view is for, beside the panel's title, or an empty string.
  read detail: string,
  read groups: { read [number]: Group },
}

-- The contexts of a manipulation. Those that a deliberate grab or key chord holds are certain as soon as they are active.
-- The others are also active for a wheel notch or a nudge, which is over before its bindings could be read.
content.CERTAIN = table.freeze { 'keyboard-manipulation', 'grab', 'payload' } :: { bindings.Context }
content.PASSING = table.freeze { 'key-routing', 'session' } :: { bindings.Context }

type Kind = 'mouse' | 'key'

local function kindOf(listed: bindings.Listed): Kind?
  local described = listed.keyboardMouse
  local first = if described then described.inputs[1] else nil
  return if first and (first.kind == 'mouse' or first.kind == 'key') then first.kind else nil
end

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
  read takes: (listed: bindings.Listed, kind: Kind) -> boolean,
}

-- The first column that takes a binding shows it.
local GENERAL: { Column } = {
  {
    id = 'mouse',
    title = 'Mouse',
    takes = function(_listed: bindings.Listed, kind: Kind): boolean
      return kind == 'mouse'
    end,
  },
  {
    id = 'panels',
    title = 'Panels',
    takes = function(listed: bindings.Listed, _kind: Kind): boolean
      return listed.subject == 'panel'
    end,
  },
  {
    id = 'session',
    title = 'Session',
    -- A modifier held on its own shows in every chord that uses it.
    takes = function(listed: bindings.Listed, _kind: Kind): boolean
      return not held(listed)
    end,
  },
}

local MANIPULATION: { Column } = {
  {
    id = 'mouse',
    title = 'Mouse',
    takes = function(_listed: bindings.Listed, kind: Kind): boolean
      return kind == 'mouse'
    end,
  },
  {
    id = 'hold',
    title = 'Hold',
    takes = function(listed: bindings.Listed, _kind: Kind): boolean
      return held(listed)
    end,
  },
  {
    id = 'keys',
    title = 'Keys',
    takes = function(_listed: bindings.Listed, _kind: Kind): boolean
      return true
    end,
  },
}

local function grouped(listing: bindings.Listing, columns: { Column }, shown: (bindings.Context) -> boolean): { Group }
  local rows: { [string]: { Row } } = {}
  for _, column in columns do
    rows[column.id] = {}
  end
  for _, listed in listing.bindings do
    local kind = kindOf(listed)
    local described = listed.keyboardMouse
    if kind and described and usable(listed) and shown(listed.context) then
      for _, column in columns do
        if column.takes(listed, kind) then
          table.insert(
            rows[column.id],
            { id = listed.id, input = notation.of(described, listing.modifier), title = listed.title }
          )
          break
        end
      end
    end
  end
  local groups: { Group } = {}
  for _, column in columns do
    groups[#groups + 1] = { id = column.id, title = column.title, rows = rows[column.id] }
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

-- The rows of the longest column, which the panel keeps room for in every view, so that it does not change size.
function content.height(view: View): number
  local longest = 0
  for _, group in view.groups do
    longest = math.max(longest, #group.rows)
  end
  return longest
end

return content
