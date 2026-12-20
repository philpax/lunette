-- Routes keys to the session that holds key routing. A coalescing holder gives way: a request for key routing commits
-- it first, and so does a press of any key other than a modifier, which then follows the normal routing order, so a
-- burst of wheel notches never swallows a chord or typing that follows it.
local contracts = require '@lunette-contracts/interaction'
local frame = require '@lunette-contracts/frame'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local keyRouting = require '../key-routing'
local endings = require './endings'
local state = require './state'

local routing = {}

type Record = state.Record
type State = state.State

local function holderOf(current: State, record: Record): keyRouting.Holder
  local context = current.context
  return table.freeze {
    key = function(event: frame.HostKeyEvent): ()
      local onKey = record.request.onKey
      if onKey and context:owns(record.owner) then
        protected.call('interaction: session key', function(): ()
          onKey(record.control, event)
        end)
      end
    end,
    text = function(event: frame.HostTextEvent): ()
      local onText = record.request.onText
      if onText and context:owns(record.owner) then
        protected.call('interaction: session text', function(): ()
          onText(record.control, event)
        end)
      end
    end,
  }
end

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
  current.routing.holder = holderOf(current, record)
end

-- Answers whether the session that holds key routing, or an earlier one, consumes the press.
function routing.key(current: State, event: frame.HostKeyEvent): boolean
  local holder = coalescing(current.routed)
  if holder and not keyRouting.modifier(event.key) then
    endings.commit(current, holder)
  end
  return keyRouting.key(current.routing, event)
end

function routing.text(current: State, event: frame.HostTextEvent): boolean
  return keyRouting.text(current.routing, event)
end

-- Forgets the consumed keys that the key state shows released.
function routing.released(current: State, isDown: (KeyCode) -> boolean): ()
  keyRouting.released(current.routing, isDown)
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
