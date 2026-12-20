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
    current.routed, current.routing.holder = nil, nil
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
    local changed: { Component } = {}
    local names: { [Component]: boolean } = {}
    for _, component in targetState.COMPONENTS do
      if record.touched[component] and not targetState.same(component, record.start, after) then
        changed[#changed + 1] = component
        names[component] = true
      end
    end
    record.last = targetState.pick(after, targetState.ALL)
    -- The drop is published while the session is still the target's, so a listener can inspect it.
    local surface = target.surface
    if surface then
      current.host.dropped(surface)
    end
    endings.finish(current, record)
    local ending = table.freeze {
      kind = 'commit' :: 'commit',
      before = targetState.pick(record.start, names),
      after = targetState.pick(after, names),
      changed = table.freeze(changed),
    }
    if #changed > 0 then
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
