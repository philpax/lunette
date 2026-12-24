-- The entries and the position of one history, and the rules that record, merge, bound, and close them. It invokes no
-- handler and reads no clock: the service passes the time, and checks and applies the entries itself.

local timeline = {}

export type Change = {
  read kind: string,
  read version: number,
  read subject: string,
  -- A merge replaces the after values, and a subject that settles on other values than it took replaces the side it
  -- took.
  before: unknown,
  after: unknown,
}

export type Entry = {
  label: string,
  coalesce: string?,
  changes: { Change },
  -- When the entry was recorded or last merged into.
  at: number,
}

export type Timeline = {
  -- Oldest first.
  entries: { Entry },
  -- How many entries are applied: undo applies the entry at the position, and redo applies the entry after it.
  position: number,
  -- The newest entry while a record can still merge into it. Undo and redo clear it.
  mergeable: Entry?,
}

export type Record = {
  read label: string,
  read coalesce: string?,
  read changes: { read [number]: Change },
}

export type Limits = {
  read capacity: number,
  -- The longest time between two records that merge.
  read interval: number,
}

function timeline.new(): Timeline
  return { entries = {}, position = 0, mergeable = nil }
end

-- A merge keeps each matching change's before values and takes its after values. Changes match by kind and subject,
-- and a merge needs every match to be of the same version.
local function merges(entry: Entry, record: Record): boolean
  for _, change in record.changes do
    for _, existing in entry.changes do
      if existing.kind == change.kind and existing.subject == change.subject and existing.version ~= change.version then
        return false
      end
    end
  end
  return true
end

local function merge(entry: Entry, record: Record, now: number): ()
  for _, change in record.changes do
    local matched = false
    for _, existing in entry.changes do
      if existing.kind == change.kind and existing.subject == change.subject then
        existing.after = change.after
        matched = true
        break
      end
    end
    if not matched then
      table.insert(entry.changes, table.clone(change))
    end
  end
  entry.label = record.label
  entry.at = now
end

-- Discards the oldest applied entries beyond the capacity, and then the newest undone ones.
function timeline.bound(history: Timeline, capacity: number): ()
  local entries = history.entries
  while #entries > capacity and history.position > 0 do
    table.remove(entries, 1)
    history.position -= 1
  end
  while #entries > capacity do
    table.remove(entries)
  end
  if history.mergeable and not table.find(entries, history.mergeable) then
    history.mergeable = nil
  end
end

-- Discards the entries after the position, then merges the record into the newest entry or adds it.
function timeline.record(history: Timeline, record: Record, now: number, limits: Limits): 'recorded' | 'merged'
  local entries = history.entries
  for index = #entries, history.position + 1, -1 do
    if entries[index] == history.mergeable then
      history.mergeable = nil
    end
    table.remove(entries, index)
  end
  local newest = history.mergeable
  if
    newest ~= nil
    and record.coalesce ~= nil
    and newest.coalesce == record.coalesce
    and entries[#entries] == newest
    and now - newest.at <= limits.interval
    and merges(newest, record)
  then
    merge(newest, record, now)
    return 'merged'
  end
  local changes: { Change } = {}
  for index, change in record.changes do
    changes[index] = table.clone(change)
  end
  local entry: Entry = { label = record.label, coalesce = record.coalesce, changes = changes, at = now }
  table.insert(entries, entry)
  history.position = #entries
  history.mergeable = entry
  timeline.bound(history, limits.capacity)
  return 'recorded'
end

-- Drops the subject's changes from every entry, and every entry left without a change, keeping the other entries on
-- their side of the position. Answers whether anything was dropped.
function timeline.close(history: Timeline, subject: string): boolean
  local entries = history.entries
  local dropped = false
  for index = #entries, 1, -1 do
    local entry = entries[index]
    for position = #entry.changes, 1, -1 do
      if entry.changes[position].subject == subject then
        table.remove(entry.changes, position)
        dropped = true
      end
    end
    if #entry.changes == 0 then
      table.remove(entries, index)
      if index <= history.position then
        history.position -= 1
      end
      if history.mergeable == entry then
        history.mergeable = nil
      end
    end
  end
  return dropped
end

-- Whether the change is still in an entry of the history.
function timeline.holds(history: Timeline, change: Change): boolean
  for _, entry in history.entries do
    if table.find(entry.changes, change) then
      return true
    end
  end
  return false
end

-- The entry that undo or redo would apply next.
function timeline.next(history: Timeline, direction: 'undo' | 'redo'): Entry?
  return if direction == 'undo' then history.entries[history.position] else history.entries[history.position + 1]
end

-- Moves the position past the entry that undo or redo applied.
function timeline.moved(history: Timeline, direction: 'undo' | 'redo'): ()
  history.position += if direction == 'undo' then -1 else 1
  history.mergeable = nil
end

return timeline
