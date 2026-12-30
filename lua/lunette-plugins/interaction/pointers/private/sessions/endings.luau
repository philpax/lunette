-- Ends sessions: a commit keeps the applied state, publishes the drop, and reports the change for the history; a
-- cancellation restores each component that the session changed; and a session whose target was hidden, closed, or
-- transform-locked ends as the contract states. Both notify the owner while it lives and release what the session held.
local contracts = require '@lunette-contracts/interaction'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local targetState = require '../target-state'
local state = require './state'

local endings = {}

type Pointer = contracts.Pointer
type Component = contracts.Component
type Record = state.Record
type State = state.State
type Waiting = state.Waiting
type Target = contracts.Target
type Commit = {
  read kind: 'commit',
  read before: contracts.TargetState,
  read after: contracts.TargetState,
  read changed: { read [number]: Component },
}

local EMPTY: { read [number]: Pointer } = table.freeze({} :: { Pointer })
local REASONS: { [contracts.SessionCancelReason]: boolean } = {
  user = true,
  frame = true,
  target = true,
  hidden = true,
  source = true,
  owner = true,
}

-- Removes a session from the live records and releases its interactors, its key routing, and its owner effect.
function endings.finish(current: State, record: Record): ()
  record.live = false
  current.byKey[record.key] = nil
  current.byView[record.view] = nil
  if current.routed == record then
    current.routed = nil
  end
  table.clear(record.lost)
  local index = table.find(current.records, record)
  if index then
    table.remove(current.records, index)
  end
  local interactors = record.interactors
  record.interactors, record.interactorView = {}, EMPTY
  for _, pointer in interactors do
    current.host.unbind(pointer)
  end
  local effect = record.effect
  record.effect = nil
  if effect then
    effect:dispose()
  end
  state.report(current)
end

local function notify(current: State, record: Record, ending: contracts.Ending): ()
  local onEnded = record.request.onEnded
  if onEnded and current.context:owns(record.owner) then
    protected.call('interaction: session ended', function(): ()
      onEnded(record.control, ending)
    end)
  end
end

-- `quiet` leaves the owner unnotified, for an owner that has ended.
function endings.cancel(current: State, record: Record, reason: contracts.SessionCancelReason, quiet: boolean?): boolean
  if not REASONS[reason] then
    error('interaction: a session cancels for one of the declared reasons, not ' .. tostring(reason), 3)
  end
  if not record.live or record.ending then
    return false
  end
  record.ending = true
  local target = record.target
  local ok, failure = true, nil :: unknown
  -- A closed or destroyed target has nothing left to restore.
  if reason ~= 'target' and not target.dead and next(record.touched) then
    -- A restore passes only the target's limits.
    ok, failure = pcall(function(): ()
      local restore = targetState.pick(record.start, record.touched)
      target:apply(targetState.checked(target:limit(restore), "a target's limit"))
    end)
  end
  endings.finish(current, record)
  if not quiet then
    notify(current, record, table.freeze { kind = 'cancel' :: 'cancel', reason = reason })
  end
  if not ok then
    error(failure, 0)
  end
  return true
end

-- The components that the session touched and that differ between its start and a state, with their values at both. The
-- width that a session gave with a content size sets the density, so it goes with a changed content size even where it is
-- the width the target had. Undone without it, the content would return at the new density.
local function difference(record: Record, after: contracts.TargetState): Commit
  local changed: { Component } = {}
  local names: { [Component]: boolean } = {}
  for _, component in targetState.COMPONENTS do
    if record.touched[component] and not targetState.same(component, record.start, after) then
      changed[#changed + 1] = component
      names[component] = true
    end
  end
  if names.contentSize and record.touched.scale then
    names.scale = true
  end
  return table.freeze {
    kind = 'commit' :: 'commit',
    before = targetState.pick(record.start, names),
    after = targetState.pick(after, names),
    changed = table.freeze(changed),
  }
end

-- A target whose owner keeps a change only on commit hears the components that the session changed, whichever
-- context began it, so an undone curve is kept as a committed one is.
local function keep(target: contracts.Target, ending: Commit): ()
  local committed = target.committed
  if committed and #ending.changed > 0 and not target.dead then
    committed(target, ending.after)
  end
end

-- The provider's own context begins the sessions that apply history entries, which record nothing.
local function recorded(current: State, record: Record): boolean
  return record.owner ~= current.context
end

-- A session that requested a content size its client has not answered yet waits, so its drop and its history entry
-- hold the size the client commits. Its owner hears the commit at once, with the state at the commit.
function endings.commit(current: State, record: Record): boolean
  if not record.live or record.ending then
    return false
  end
  local target = record.target
  if target.dead then
    return endings.cancel(current, record, 'target')
  end
  record.ending = true
  local ok, failure = pcall(function(): ()
    local after = targetState.checked(target:state(), "a target's state")
    local ending = difference(record, after)
    record.last = targetState.pick(after, targetState.ALL)
    keep(target, ending)
    if record.touched.contentSize and target.resizing then
      endings.finish(current, record)
      local waiting: Waiting = { record = record, records = recorded(current, record), settled = {}, elapsed = 0 }
      table.insert(current.waiting, waiting)
      notify(current, record, ending)
      return
    end
    -- The drop is published while the session is still the target's, so a listener can inspect it. It carries the
    -- target's state as the waiting path's drop does.
    current.host.dropped(target, targetState.pick(after, targetState.ALL))
    endings.finish(current, record)
    if #ending.changed > 0 and recorded(current, record) then
      current.host.committed(target, ending)
    end
    notify(current, record, ending)
  end)
  if record.live then
    endings.finish(current, record)
  end
  if not ok then
    error(failure, 0)
  end
  return true
end

-- Publishes a waiting commit's drop and records its change with the state its target has taken: the size the client
-- committed in answer, or the size it held when the deadline passed. A closed target publishes nothing, because its closure
-- drops its entries.
local function publish(current: State, waiting: Waiting): ()
  local index = table.find(current.waiting, waiting)
  if index == nil then
    return
  end
  table.remove(current.waiting, index)
  local record = waiting.record
  local target = record.target
  if target.dead then
    return
  end
  local taken: contracts.TargetState? = nil
  protected.call('interaction: resize commit', function(): ()
    local after = targetState.checked(target:state(), "a target's state")
    taken = after
    local ending = difference(record, after)
    current.host.dropped(target, targetState.pick(after, targetState.ALL))
    if #ending.changed > 0 and waiting.records then
      current.host.committed(target, ending)
    end
  end)
  local state = taken
  if state == nil or target.dead then
    return
  end
  for _, run in waiting.settled do
    protected.call('interaction: resize settled', function(): ()
      run(state)
    end)
  end
end

-- Runs once the target's latest waiting commit publishes, with the target's state then, or at once with its state now
-- when no commit on it waits.
function endings.settled(current: State, key: unknown, target: Target, run: (contracts.TargetState) -> ()): ()
  for index = #current.waiting, 1, -1 do
    local waiting = current.waiting[index]
    if waiting.record.key == key then
      table.insert(waiting.settled, run)
      return
    end
  end
  if not target.dead then
    protected.call('interaction: settled', function(): ()
      run(targetState.checked(target:state(), "a target's state"))
    end)
  end
end

-- Publishes each waiting commit whose client has answered the request, whose target has closed, or whose deadline has
-- passed. At the deadline the target's surface stops waiting for its client.
function endings.advance(current: State, dt: number): ()
  for _, waiting in table.clone(current.waiting) do
    waiting.elapsed += dt
    local target = waiting.record.target
    if target.dead or not target.resizing then
      publish(current, waiting)
    elseif waiting.elapsed >= current.host.deadline then
      local surface = target.surface
      local abandon = if surface then surface.abandonResize else nil
      if surface and abandon then
        protected.call('interaction: resize deadline', function(): ()
          abandon(surface)
        end)
      end
      publish(current, waiting)
    end
  end
end

-- Publishes the waiting commits of one target at once, or of every target, such as before a new session on the
-- target, so the change is recorded before what follows it.
function endings.flush(current: State, key: unknown?): ()
  for _, waiting in table.clone(current.waiting) do
    if key == nil or waiting.record.key == key then
      publish(current, waiting)
    end
  end
end

-- Answers whether a commit on the target waits for its client, or, without a target, whether a commit waits whose
-- change the history has not recorded yet.
function endings.waiting(current: State, key: unknown?): boolean
  for _, waiting in current.waiting do
    if if key == nil then waiting.records else waiting.record.key == key then
      return true
    end
  end
  return false
end

-- Answers whether the session survives its target's state: a hidden target cancels it with the hidden reason, a dead
-- one with the target reason, and a transform lock commits it where the user stopped it. A toolkit surface is dead
-- while it is hidden, so hiding is checked first.
function endings.settle(current: State, record: Record): boolean
  if not record.live or record.ending then
    return false
  elseif record.target.hidden then
    endings.cancel(current, record, 'hidden')
    return false
  elseif record.target.dead then
    endings.cancel(current, record, 'target')
    return false
  elseif record.target.transformLocked then
    endings.commit(current, record)
    return false
  end
  return true
end

return endings
