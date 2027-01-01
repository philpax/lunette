-- Holds stable slots for live windows of each saved identity. A window property keeps a committed slot across source
-- reloads. A window that still borrows its slot commits none, so a reload compares the window again.
local lunette = require '@lunette'

local slots = {}

local PROPERTY = 'lunette.slot'

-- Whether a window kept its slot from before a source reload or took a new one.
export type Arrival = 'new' | 'kept'

type Held = { window: lunette.Window, key: string, slot: number, arrival: Arrival? }

export type Identified =
  { read kind: 'window', read source: lunette.Window }
  | { read kind: 'monitor', read source: lunette.Monitor }

export type Slots = {
  read key: (Slots, Identified) -> string?,
  read held: (Slots, lunette.Window) -> number?,
  -- Returns the held slot or lowest free slot without recording it.
  read slotFor: (Slots, lunette.Window) -> number?,
  read hold: (Slots, lunette.Window) -> number?,
  -- Whether the window neither holds a slot nor kept one.
  read fresh: (Slots, lunette.Window) -> boolean,
  -- Whether the window kept a slot from before a source reload.
  read kept: (Slots, lunette.Window) -> boolean,
  -- Keeps the held slot for the rest of the window's life.
  read commit: (Slots, lunette.Window) -> (),
  -- How a holding window came to its slot, the first time that this is asked, and nil afterwards.
  read arrival: (Slots, lunette.Window) -> Arrival?,
  -- The identity and slot that a window holds, also after it closed until it is released.
  read last: (Slots, lunette.Window) -> (string?, number?),
  read release: (Slots, lunette.Window) -> (),
  -- Releases the windows that closed while no provider was active.
  read prune: (Slots) -> (),
  -- The live windows that hold a slot of an identity, or of any.
  read windows: (Slots, key: string?) -> { lunette.Window },
  -- Gives a holding window another slot. A live window that held it takes the first window's slot and is returned.
  read move: (Slots, lunette.Window, number) -> lunette.Window?,
}

-- The identity saved state is keyed on: a window's application id or a monitor's id when it is a non-empty
-- string, or nil for a target that is not saved.
local function key(target: Identified): string?
  if target.source.dead then
    return nil
  end
  local key: unknown
  if target.kind == 'window' then
    key = (target.source :: lunette.Window).appId
  else
    key = (target.source :: lunette.Monitor).id
  end
  if type(key) ~= 'string' or key == '' then
    return nil
  end
  return key
end

-- `reserved` tells whether a free slot is not for a new window.
function slots.new(reserved: ((lunette.Window, key: string, slot: number) -> boolean)?): Slots
  local holds: { [number]: Held } = {}
  local taken = reserved
    or function(_window: lunette.Window, _key: string, _slot: number): boolean
      return false
    end

  local function windowKey(window: lunette.Window): string?
    return key { kind = 'window', source = window }
  end

  local function live(entry: Held?): Held?
    if entry and not entry.window.dead then
      return entry
    end
    return nil
  end

  local function keptSlot(window: lunette.Window): number?
    local slot = window:getProperty(PROPERTY)
    return if type(slot) == 'number' and slot >= 1 and slot % 1 == 0 then slot else nil
  end

  local function lowestFree(window: lunette.Window, identity: string): number
    local used: { [number]: boolean } = {}
    for _, entry in pairs(holds) do
      if entry.key == identity and not entry.window.dead then
        used[entry.slot] = true
      end
    end
    local slot = 1
    while used[slot] or taken(window, identity, slot) do
      slot += 1
    end
    return slot
  end

  local function held(_self: Slots, window: lunette.Window): number?
    local entry = live(holds[window.id])
    return entry and entry.slot
  end

  -- The slot that the window kept, unless another live window holds it.
  local function kept(window: lunette.Window, identity: string): number?
    local slot = keptSlot(window)
    for _, entry in holds do
      if entry.key == identity and entry.slot == slot and entry.window.id ~= window.id and live(entry) then
        return nil
      end
    end
    return slot
  end

  return {
    key = function(_self: Slots, target: Identified): string?
      return key(target)
    end,
    held = held,
    slotFor = function(self: Slots, window: lunette.Window): number?
      local identity = windowKey(window)
      if not identity then
        return nil
      end
      return held(self, window) or kept(window, identity) or lowestFree(window, identity)
    end,
    hold = function(self: Slots, window: lunette.Window): number?
      local identity = if window.dead then nil else windowKey(window)
      if not identity then
        return nil
      end
      local existing = held(self, window)
      if existing then
        return existing
      end
      local before = kept(window, identity)
      local slot = before or lowestFree(window, identity)
      holds[window.id] = { window = window, key = identity, slot = slot, arrival = if before then 'kept' else 'new' }
      return slot
    end,
    fresh = function(self: Slots, window: lunette.Window): boolean
      return held(self, window) == nil and keptSlot(window) == nil
    end,
    kept = function(_self: Slots, window: lunette.Window): boolean
      return keptSlot(window) ~= nil
    end,
    commit = function(self: Slots, window: lunette.Window): ()
      local slot = held(self, window)
      if slot and keptSlot(window) ~= slot then
        window:setProperty(PROPERTY, slot)
      end
    end,
    arrival = function(_self: Slots, window: lunette.Window): Arrival?
      local entry = live(holds[window.id])
      if not entry then
        return nil
      end
      local arrival = entry.arrival
      entry.arrival = nil
      return arrival
    end,
    last = function(_self: Slots, window: lunette.Window): (string?, number?)
      local entry = holds[window.id]
      if not entry then
        return nil, nil
      end
      return entry.key, entry.slot
    end,
    release = function(_self: Slots, window: lunette.Window): ()
      holds[window.id] = nil
    end,
    prune = function(_self: Slots): ()
      for id, entry in holds do
        if entry.window.dead then
          holds[id] = nil
        end
      end
    end,
    windows = function(_self: Slots, identity: string?): { lunette.Window }
      local result: { lunette.Window } = {}
      for _, entry in holds do
        if (identity == nil or entry.key == identity) and not entry.window.dead then
          table.insert(result, entry.window)
        end
      end
      return result
    end,
    move = function(_self: Slots, window: lunette.Window, slot: number): lunette.Window?
      local entry = assert(live(holds[window.id]), 'the window holds no slot')
      local displaced: lunette.Window? = nil
      for _, other in holds do
        if other ~= entry and other.key == entry.key and other.slot == slot and live(other) then
          other.slot = entry.slot
          if keptSlot(other.window) then
            other.window:setProperty(PROPERTY, other.slot)
          end
          displaced = other.window
        end
      end
      entry.slot = slot
      window:setProperty(PROPERTY, slot)
      return displaced
    end,
  }
end

return slots
