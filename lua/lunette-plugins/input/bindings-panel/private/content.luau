-- Chooses which mouse and keyboard bindings the panel shows, and puts them into columns by what they do: each action once,
-- with the inputs that do it. Only what works now shows: a gesture where the cursor is on something that it acts on, and a
-- binding while its owner offers it. While the user moves, rotates, or otherwise manipulates a panel with the mouse or the
-- keyboard, those are the bindings that act on the manipulation.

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
-- What the user can act on now.
export type Situation = {
  -- The class of what the cursor is on, or `empty`.
  read surface: bindings.SurfaceClass,
  -- What an action on a panel acts on, which heads its column.
  read subject: string,
  -- What the view is for, or what it takes to use it, beside the panel's title.
  read detail: string,
  read entered: (bindings.Context) -> boolean,
  read offered: (string) -> boolean,
}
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

-- The bindings a user can act on in a running session: neither refused nor limited to the simulator or safe mode. The
-- status line names the chord of host input capture.
local function usable(listed: bindings.Listed): boolean
  return listed.refused == nil
    and listed.availability == nil
    and listed.keyboardMouse ~= nil
    and listed.entry ~= 'native/capture'
end

-- The contexts outside a manipulation. The first always holds.
local GENERAL_CONTEXTS: { bindings.Context } = { 'always', 'selection', 'selecting-panels' }

-- Whether an input does what the mouse does in every application, such as a click on content, which needs no telling.
local function ordinary(listed: bindings.Listed, input: bindings.Input): boolean
  return listed.context == 'always'
    and input.kind == 'mouse'
    and #(input.modifiers or {}) == 0
    and input.surfaces ~= nil
    and table.find(input.surfaces :: { string }, 'content') ~= nil
end

local function same<T>(first: { read [number]: T }?, second: { read [number]: T }?): boolean
  local a, b = first or {}, second or {}
  for _, value in a do
    if not table.find(b, value) then
      return false
    end
  end
  return #a == #b
end

-- Whether another input of the binding is the same gesture with fewer modifiers, which is the one worth showing.
local function redundant(input: bindings.Input, inputs: { read [number]: bindings.Input }): boolean
  if input.kind ~= 'mouse' then
    return false
  end
  local modifiers = input.modifiers or {}
  for _, other in inputs do
    if
      other.kind == 'mouse'
      and #(other.modifiers or {}) < #modifiers
      and same(other.controls, input.controls)
      and same(other.gestures, input.gestures)
      and same(other.surfaces, input.surfaces)
    then
      return true
    end
  end
  return false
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

type Action = {
  read title: string,
  read mouse: { notation.Named },
  read keys: { notation.Named },
  -- Every way to do the action, including those that do nothing now, which decides its place in every situation.
  read ways: { notation.Named },
  read place: number,
}

-- The lines of a column's actions. Those with the most ways to do them come first, because they are the ones that users
-- reach for most, and the others keep the order in which plugins registered them. An action therefore keeps its place
-- among the others wherever the cursor is.
local function linesOf(actions: { Action }): { Line }
  table.sort(actions, function(first: Action, second: Action): boolean
    if #first.ways ~= #second.ways then
      return #first.ways > #second.ways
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

type Rules = {
  read columns: { Column },
  -- Whether the view is about the binding at all, and whether the binding and one of its inputs do something now.
  read considers: (bindings.Listed) -> boolean,
  read shows: (bindings.Listed) -> boolean,
  read fits: (bindings.Listed, bindings.Input) -> boolean,
}

-- Bindings with one title in one column are one action.
local function grouped(listing: bindings.Listing, rules: Rules): { Group }
  local found: { { Action } } = {}
  local named: { { [string]: Action } } = {}
  for index in rules.columns do
    found[index], named[index] = {}, {}
  end
  for _, listed in listing.bindings do
    local described = listed.keyboardMouse
    if described == nil or not usable(listed) or not rules.considers(listed) then
      continue
    end
    for index, column in rules.columns do
      if column.takes(listed) then
        local actions = found[index]
        local action = named[index][listed.title]
        if not action then
          action = { title = listed.title, mouse = {}, keys = {}, ways = {}, place = #actions }
          named[index][listed.title] = action
          actions[#actions + 1] = action
        end
        local all: { bindings.Input }, now: { bindings.Input } = {}, {}
        local shown = rules.shows(listed)
        for _, input in described.inputs do
          if not redundant(input, described.inputs) then
            table.insert(all, input)
            if shown and rules.fits(listed, input) then
              table.insert(now, input)
            end
          end
        end
        join(action.ways, notation.list({ label = '', inputs = all }, listing.modifier))
        join(action.mouse, notation.list({ label = '', inputs = now }, listing.modifier, 'mouse'))
        join(action.keys, notation.list({ label = '', inputs = now }, listing.modifier, 'key'))
        break
      end
    end
  end
  local groups: { Group } = {}
  for index, column in rules.columns do
    groups[index] = { id = column.id, title = column.title, lines = linesOf(found[index]) }
  end
  return groups
end

function content.general(listing: bindings.Listing, situation: Situation): View
  local groups = grouped(listing, {
    columns = GENERAL,
    considers = function(listed: bindings.Listed): boolean
      return table.find(GENERAL_CONTEXTS, listed.context) ~= nil
    end,
    shows = function(listed: bindings.Listed): boolean
      return (listed.context == 'always' or situation.entered(listed.context)) and situation.offered(listed.id)
    end,
    fits = function(listed: bindings.Listed, input: bindings.Input): boolean
      if ordinary(listed, input) then
        return false
      end
      local surfaces = if input.kind == 'mouse' then input.surfaces else nil
      return surfaces == nil or table.find(surfaces :: { string }, situation.surface) ~= nil
    end,
  })
  groups[1] = { id = groups[1].id, title = situation.subject, lines = groups[1].lines }
  return { detail = situation.detail, groups = groups }
end

function content.manipulation(listing: bindings.Listing, situation: Situation): View
  local function active(listed: bindings.Listed): boolean
    local context = listed.context
    return (table.find(content.CERTAIN, context) ~= nil or table.find(content.PASSING, context) ~= nil)
      and situation.entered(context)
  end
  return {
    detail = situation.detail,
    groups = grouped(listing, {
      columns = MANIPULATION,
      considers = active,
      shows = function(listed: bindings.Listed): boolean
        return situation.offered(listed.id)
      end,
      fits = function(_listed: bindings.Listed, _input: bindings.Input): boolean
        return true
      end,
    }),
  }
end

-- Tells one situation from another by everything that a general view depends on.
function content.signature(listing: bindings.Listing, situation: Situation): string
  local parts = { situation.surface, situation.subject, situation.detail }
  for _, context in GENERAL_CONTEXTS do
    table.insert(parts, if context == 'always' or situation.entered(context) then '1' else '0')
  end
  for _, listed in listing.bindings do
    if usable(listed) and table.find(GENERAL_CONTEXTS, listed.context) then
      table.insert(parts, if situation.offered(listed.id) then '1' else '0')
    end
  end
  return table.concat(parts, ' ')
end

-- The lines of the longest column.
function content.height(view: View): number
  local longest = 0
  for _, group in view.groups do
    longest = math.max(longest, #group.lines)
  end
  return longest
end

return content
