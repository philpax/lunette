-- Coalesces consecutive steps on one target into one session: the session commits once the coalescing interval passes
-- without a proposal while its owner does not hold it open, and a request for another session on its target, or an
-- undo or a redo, commits it first.
local endings = require './endings'
local state = require './state'

local coalescing = {}

type Record = state.Record
type State = state.State

local function open(record: Record?): Record?
  return if record and record.live and record.coalesce and not record.ending then record else nil
end

-- The live session of a target, after ending one whose target has been hidden or has died.
function coalescing.current(current: State, key: unknown): Record?
  local record = current.byKey[key]
  if record and (record.target.hidden or record.target.dead) then
    endings.settle(current, record)
    return nil
  end
  return record
end

-- Answers whether a target is free for a new session, after committing a coalescing session on it.
function coalescing.free(current: State, key: unknown): boolean
  local record = open(coalescing.current(current, key))
  if record then
    endings.commit(current, record)
  end
  return coalescing.current(current, key) == nil
end

-- Advances a live coalescing session by seconds, and commits it once the interval passes without a step. A session
-- that its owner holds open waits.
function coalescing.advance(current: State, record: Record, dt: number): ()
  if open(record) and not record.heldOpen then
    record.idle += dt
    if record.idle >= current.host.coalescing then
      endings.commit(current, record)
    end
  end
end

-- Commits every coalescing session, so the history sees its change before an undo or a redo.
function coalescing.settle(current: State): ()
  for _, record in table.clone(current.records) do
    if open(record) then
      endings.commit(current, record)
    end
  end
end

return coalescing
