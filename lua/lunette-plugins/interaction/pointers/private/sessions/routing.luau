-- Routes keys to the session that holds key routing, which consumes each one. Escape cancels the session, so no mechanism
-- repeats that rule. A coalescing holder gives way: a request for key routing commits it first, and so does a press of
-- any key other than a modifier, which then follows the normal routing order, so a burst of wheel notches never swallows
-- a chord or typing that follows it. The frame sends a key's repeats where its press went, so a consumed key still held
-- when the session ends produces no press elsewhere. A session can pass a press on, which then follows the normal routing
-- order.
local contracts = require '@lunette-contracts/interaction'
local frame = require '@lunette-contracts/frame'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local endings = require './endings'
local state = require './state'

local routing = {}

type Record = state.Record
type State = state.State

-- The modifier keys, whose presses stay with a coalescing session.
local MODIFIERS: { [string]: boolean } = {
  lshift = true,
  rshift = true,
  lctrl = true,
  rctrl = true,
  lalt = true,
  ralt = true,
  lgui = true,
  rgui = true,
}

local function coalescing(record: Record?): Record?
  return if record and record.live and record.coalesce and not record.ending then record else nil
end

-- Answers whether key routing is free, after committing a coalescing session that holds it.
function routing.free(current: State): boolean
  local holder = coalescing(current.routed)
  if holder then
    endings.commit(current, holder)
  end
  return current.routed == nil
end

function routing.route(current: State, record: Record): ()
  record.keyRouting = true
  current.routed = record
end

local function passes(current: State, record: Record, event: frame.HostKeyEvent): boolean
  local passKey = record.request.passKey
  local passed = false
  if passKey and not event.isRepeat and current.context:owns(record.owner) then
    protected.call('interaction: session key pass', function(): ()
      passed = passKey(record.control, event) == true
    end)
  end
  return passed
end

-- Answers whether the session that holds key routing consumes the press or the repeat.
function routing.key(current: State, event: frame.HostKeyEvent): boolean
  local coalesced = coalescing(current.routed)
  if coalesced and not MODIFIERS[event.key] then
    endings.commit(current, coalesced)
  end
  local record = current.routed
  if not record then
    return false
  end
  local onKey = record.request.onKey
  if event.key == 'escape' and current.host.cancels() then
    if not event.isRepeat then
      endings.cancel(current, record, 'user' :: contracts.SessionCancelReason)
    end
  elseif passes(current, record, event) then
    return false
  elseif onKey and current.context:owns(record.owner) then
    protected.call('interaction: session key', function(): ()
      onKey(record.control, event)
    end)
  end
  return true
end

function routing.text(current: State, event: frame.HostTextEvent): boolean
  local record = current.routed
  if not record then
    return false
  end
  local onText = record.request.onText
  if onText and current.context:owns(record.owner) then
    protected.call('interaction: session text', function(): ()
      onText(record.control, event)
    end)
  end
  return true
end

-- The mouse and the keyboard stopped reaching lunette, so every session they drive cancels with the source reason.
function routing.sourceEnded(current: State): ()
  for _, record in table.clone(current.records) do
    if record.kind == 'mouse' or record.keyRouting then
      endings.cancel(current, record, 'source' :: contracts.SessionCancelReason)
    end
  end
end

return routing
