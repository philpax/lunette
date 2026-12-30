-- Recognises the windows that an application opens again, by titles that tell them apart. An application often sets a
-- window's title after it opens the window, so a new window is compared until it has been open for a while.

local lunette = require '@lunette'
local panelProperties = require '@lunette-contracts/panel-properties'
local format = require './format'
local slots = require './slots'
local titles = require './titles'

local returning = {}

-- How long an application takes at most to close its windows as it quits, in seconds. A window that closed longer before
-- the application's other windows was closed on its own, so nothing opens it again.
local QUITTING = 10
-- How often windows that closed on their own are looked for, in seconds.
local INTERVAL = 1

-- When a window closed in this session, its process, and the newest window that was open then. An older window of the same
-- application shows that the application still runs.
type Closed = { read at: number, read process: number?, read newest: number }

export type Absent = {
  read entry: format.Entry,
  read properties: panelProperties.PanelProperties?,
  read closed: Closed?,
}

export type Match = { read window: lunette.Window, read absent: Absent }

export type Step = {
  read matches: { Match },
  -- The windows that keep the slot that they opened in.
  read settled: { lunette.Window },
  -- The entries of windows that do not come back.
  read forgotten: { format.Entry },
}

type Waiting = { read window: lunette.Window, read key: string, read launched: boolean, read since: number }

export type Returning = {
  read expect: (Returning, Absent) -> (),
  -- Expects a window that just closed, unless its application keeps running without it.
  read closed: (Returning, lunette.Window, format.Entry, panelProperties.PanelProperties?) -> (),
  -- Forgets the absent window of a slot, because the window that saved it is still open.
  read present: (Returning, key: string, slot: number) -> (),
  -- Starts to compare a window. A launched window stays where it was launched unless its application opens another.
  read opened: (Returning, lunette.Window, key: string, launched: boolean) -> (),
  -- Stops comparing a window that the user placed.
  read settle: (Returning, lunette.Window) -> (),
  read waits: (Returning, lunette.Window) -> boolean,
  -- Whether a window occupies the slot of an absent window that can still come back.
  read borrows: (Returning, lunette.Window, slot: number) -> boolean,
  read step: (Returning, dt: number) -> Step,
}

local function processOf(window: lunette.Window): number?
  local process = window.process
  return if process then process.id else nil
end

-- `limit` is how long a window is compared after it opens, in seconds.
function returning.new(limit: number, held: slots.Slots): Returning
  local absent: { [string]: { [number]: Absent } } = {}
  local waiting: { [number]: Waiting } = {}
  -- When each application that opened one of its windows again last opened a window.
  local returned: { [string]: number } = {}
  local clock, swept = 0, 0
  -- The fingerprints of the titles seen while windows are compared, which happens every frame. False marks a title that
  -- does not tell a window apart.
  local known: { [string]: { [string]: string | false } } = {}

  local function fingerprint(window: lunette.Window, key: string): string?
    local title = window.title
    if not title then
      return nil
    end
    local seen = known[key] or {}
    known[key] = seen
    local cached = seen[title]
    if cached ~= nil then
      return if cached == false then nil else cached
    end
    local found = titles.fingerprint(title, key)
    seen[title] = if found then found else false
    return found
  end

  local function companion(window: lunette.Window, key: string): boolean
    for _, other in held:windows(key) do
      if other.id ~= window.id and processOf(other) == processOf(window) then
        return true
      end
    end
    return false
  end

  local function running(key: string, closed: Closed): boolean
    for _, window in held:windows(key) do
      if window.id <= closed.newest and processOf(window) == closed.process then
        return true
      end
    end
    return false
  end

  local function available(key: string, candidate: Absent): boolean
    local closed = candidate.closed
    return closed == nil or not running(key, closed)
  end

  local function expect(candidate: Absent): ()
    local entry = candidate.entry
    local candidates = absent[entry.key] or {}
    absent[entry.key] = candidates
    candidates[entry.slot] = candidate
  end

  -- The absent window with the title, unless another absent or open window has it too.
  local function find(window: lunette.Window, key: string, candidates: { [number]: Absent }): Absent?
    local title = fingerprint(window, key)
    if not title then
      return nil
    end
    local found: Absent? = nil
    for _, candidate in candidates do
      if candidate.entry.title == title and available(key, candidate) then
        if found then
          return nil
        end
        found = candidate
      end
    end
    if not found then
      return nil
    end
    for _, other in held:windows(key) do
      if other.id ~= window.id and fingerprint(other, key) == title then
        return nil
      end
    end
    return found
  end

  return {
    expect = function(_self: Returning, candidate: Absent): ()
      expect(candidate)
    end,
    closed = function(
      _self: Returning,
      window: lunette.Window,
      entry: format.Entry,
      properties: panelProperties.PanelProperties?
    ): ()
      local newest = window.id
      for _, other in held:windows(entry.key) do
        newest = math.max(newest, other.id)
      end
      expect {
        entry = entry,
        properties = properties,
        closed = { at = clock, process = processOf(window), newest = newest },
      }
    end,
    present = function(_self: Returning, key: string, slot: number): ()
      local candidates = absent[key]
      if candidates then
        candidates[slot] = nil
      end
    end,
    opened = function(_self: Returning, window: lunette.Window, key: string, launched: boolean): ()
      waiting[window.id] = { window = window, key = key, launched = launched, since = clock }
      if returned[key] then
        returned[key] = clock
      end
    end,
    settle = function(_self: Returning, window: lunette.Window): ()
      waiting[window.id] = nil
    end,
    waits = function(_self: Returning, window: lunette.Window): boolean
      return waiting[window.id] ~= nil
    end,
    borrows = function(_self: Returning, window: lunette.Window, slot: number): boolean
      local entry = waiting[window.id]
      local candidates = if entry then absent[entry.key] else nil
      return candidates ~= nil and candidates[slot] ~= nil
    end,
    step = function(_self: Returning, dt: number): Step
      clock += dt
      local matches: { Match } = {}
      local settled: { lunette.Window } = {}
      local forgotten: { format.Entry } = {}

      -- The oldest window goes first, so that the outcome does not depend on the order of the table.
      local ids: { number } = {}
      for id in waiting do
        table.insert(ids, id)
      end
      table.sort(ids)
      local busy: { [string]: boolean } = {}
      for _, id in ids do
        local entry = waiting[id]
        local window, candidates = entry.window, absent[entry.key]
        if window.dead then
          waiting[id] = nil
          continue
        end
        local alone = entry.launched and not companion(window, entry.key)
        local found = if candidates and not alone then find(window, entry.key, candidates) else nil
        if found and candidates then
          candidates[found.entry.slot] = nil
          waiting[id] = nil
          returned[entry.key] = clock
          table.insert(matches, { window = window, absent = found })
        elseif clock - entry.since >= limit then
          waiting[id] = nil
          table.insert(settled, window)
        else
          busy[entry.key] = true
        end
      end

      local sweep = clock - swept >= INTERVAL
      if sweep then
        swept = clock
      end
      for key, candidates in absent do
        -- An application that opened some of its windows again, and opens no more, does not open the others.
        local latest = returned[key]
        local finished = latest ~= nil and not busy[key] and clock - latest >= limit
        for slot, candidate in candidates do
          local closed = candidate.closed
          local alone = sweep and closed ~= nil and clock - closed.at >= QUITTING and running(key, closed)
          if alone or (finished and available(key, candidate)) then
            candidates[slot] = nil
            table.insert(forgotten, candidate.entry)
          end
        end
        if finished then
          returned[key] = nil
        end
        if next(candidates) == nil then
          absent[key] = nil
        end
      end
      if next(waiting) == nil then
        table.clear(known)
      end
      return { matches = matches, settled = settled, forgotten = forgotten }
    end,
  }
end

return returning
