-- Recognises the windows that an application opens again, by titles that tell them apart, and by size where a title has
-- changed. An application often sets a window's title after it opens the window, so a new window is compared until it has
-- been open for a while. Until then it borrows the slot that it opened in, and the entry of an absent window in that slot
-- stays as it was.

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
-- How long an application opens no window before the windows whose titles nothing recognised are told apart in other ways,
-- in seconds.
local QUIET = 3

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
  -- The windows that keep the slot that they hold.
  read settled: { lunette.Window },
  -- The entries whose windows do not come back, or did not while their application opened its windows.
  read forgotten: { format.Entry },
  -- Whether an application finished opening its windows, so no slot of it is borrowed any more.
  read finished: boolean,
}

type Waiting = {
  read window: lunette.Window,
  read key: string,
  read launched: boolean,
  -- Whether the window opened as its application started, when an application opens its windows again.
  read early: boolean,
  read since: number,
}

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
  -- Whether the window is, or on opening would be, among those that an application opens again, which stand at the places
  -- of the slots that they borrow.
  read reopens: (Returning, lunette.Window, key: string) -> boolean,
  -- Whether a waiting window stands at the place of its slot.
  read stands: (Returning, lunette.Window) -> boolean,
  -- Whether a slot is kept for an absent window, so that the given new window takes another.
  read keeps: (Returning, lunette.Window, key: string, slot: number) -> boolean,
  -- Whether a window holds the slot of an absent window whose application still opens windows.
  read borrows: (Returning, lunette.Window, key: string, slot: number) -> boolean,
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
  -- When the first window of each running application opened, by its identity and process.
  local started: { [string]: number } = {}
  -- When each application last opened a window, and when each that opened one of its windows again last did.
  local latest: { [string]: number } = {}
  local returned: { [string]: number } = {}
  -- The applications that still open windows.
  local opening: { [string]: boolean } = {}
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

  local function expected(key: string): { Absent }
    local result: { Absent } = {}
    for _, candidate in absent[key] or {} do
      if available(key, candidate) then
        table.insert(result, candidate)
      end
    end
    return result
  end

  local function expect(candidate: Absent): ()
    if limit <= 0 then
      return
    end
    local entry = candidate.entry
    local candidates = absent[entry.key] or {}
    absent[entry.key] = candidates
    candidates[entry.slot] = candidate
  end

  local function instance(window: lunette.Window, key: string): string
    return key .. '\0' .. tostring(processOf(window))
  end

  local function starts(window: lunette.Window, key: string): boolean
    if not companion(window, key) then
      return true
    end
    local since = started[instance(window, key)]
    return since ~= nil and clock - since < limit
  end

  local function occupied(key: string, slot: number): boolean
    local candidate = if absent[key] then absent[key][slot] else nil
    return candidate ~= nil and available(key, candidate)
  end

  -- The absent window with the title. Absent windows that share a title show the same page, so the lowest slot serves.
  local function find(window: lunette.Window, key: string): Absent?
    local title = fingerprint(window, key)
    if not title then
      return nil
    end
    local found: Absent? = nil
    for _, candidate in expected(key) do
      if candidate.entry.title == title and (found == nil or candidate.entry.slot < found.entry.slot) then
        found = candidate
      end
    end
    return found
  end

  -- Whether the window is among those that its application opened again, now that it opens no more. The title of a window
  -- that is still unrecognised can have changed, or a browser can have put a new tab in front.
  local function leftOver(entry: Waiting): boolean
    local key = entry.key
    return entry.early and returned[key] ~= nil and clock - (latest[key] or clock) >= QUIET
  end

  -- The absent window whose content had the size of the given one. A browser opens each window at the size that it had,
  -- also when the page in it has another title now. A size that two windows share tells neither apart.
  local function sized(entry: Waiting): Absent?
    if not leftOver(entry) then
      return nil
    end
    local width, height = entry.window.width, entry.window.height
    for _, other in waiting do
      local window = other.window
      if other ~= entry and other.key == entry.key and window.width == width and window.height == height then
        return nil
      end
    end
    local found: Absent? = nil
    for _, candidate in expected(entry.key) do
      if candidate.entry.contentWidth == width and candidate.entry.contentHeight == height then
        if found then
          return nil
        end
        found = candidate
      end
    end
    return found
  end

  -- The last absent window, for the last window that nothing recognised.
  local function remaining(entry: Waiting): Absent?
    local key = entry.key
    if not leftOver(entry) then
      return nil
    end
    for _, other in waiting do
      if other ~= entry and other.key == key then
        return nil
      end
    end
    local candidates = expected(key)
    return if #candidates == 1 then candidates[1] else nil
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
      if not companion(window, key) then
        started[instance(window, key)] = clock
      end
      waiting[window.id] =
        { window = window, key = key, launched = launched, early = starts(window, key), since = clock }
      latest[key] = clock
      opening[key] = true
    end,
    settle = function(_self: Returning, window: lunette.Window): ()
      waiting[window.id] = nil
    end,
    waits = function(_self: Returning, window: lunette.Window): boolean
      return waiting[window.id] ~= nil
    end,
    reopens = function(_self: Returning, window: lunette.Window, key: string): boolean
      return starts(window, key) and #expected(key) > 0
    end,
    stands = function(_self: Returning, window: lunette.Window): boolean
      local entry = waiting[window.id]
      return entry ~= nil and entry.early and not entry.launched
    end,
    keeps = function(_self: Returning, window: lunette.Window, key: string, slot: number): boolean
      return occupied(key, slot) and not starts(window, key)
    end,
    borrows = function(_self: Returning, _window: lunette.Window, key: string, slot: number): boolean
      return opening[key] == true and occupied(key, slot)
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
        local window, key = entry.window, entry.key
        if window.dead then
          waiting[id] = nil
          continue
        end
        local alone = entry.launched and not companion(window, key)
        local found = if alone then nil else find(window, key) or sized(entry) or remaining(entry)
        if found then
          absent[key][found.entry.slot] = nil
          waiting[id] = nil
          returned[key] = clock
          table.insert(matches, { window = window, absent = found })
        elseif clock - entry.since >= limit then
          waiting[id] = nil
          table.insert(settled, window)
        else
          busy[key] = true
        end
      end

      local sweep = clock - swept >= INTERVAL
      if sweep then
        swept = clock
      end
      local finished = false
      for key in opening do
        -- An application can open its windows one after another, each recognised at once, so the end takes a while to show.
        if busy[key] or clock - (latest[key] or clock) < limit then
          continue
        end
        opening[key] = nil
        finished = true
        -- An application that opened some of its windows again does not open the others. One that opened none can still do
        -- so when the user asks for them, so they stay in memory, but the next session does not expect them.
        for _, candidate in expected(key) do
          table.insert(forgotten, candidate.entry)
          if returned[key] then
            absent[key][candidate.entry.slot] = nil
          end
        end
        returned[key] = nil
      end
      for key, candidates in absent do
        for slot, candidate in candidates do
          local closed = candidate.closed
          if sweep and closed and clock - closed.at >= QUITTING and running(key, closed) then
            candidates[slot] = nil
            table.insert(forgotten, candidate.entry)
          end
        end
        if next(candidates) == nil then
          absent[key] = nil
        end
      end
      if next(waiting) == nil then
        table.clear(known)
      end
      return { matches = matches, settled = settled, forgotten = forgotten, finished = finished }
    end,
  }
end

return returning
