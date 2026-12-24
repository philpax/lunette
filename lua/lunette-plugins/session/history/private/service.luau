-- Serves lunette/history for one activation over a timeline that outlives it: handler registration, validated records,
-- closures, and undo and redo, which settle the producers' pending changes, refuse while a producer holds a change it
-- has not recorded, then check every change of an entry and apply them only when all are ready.

local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/history'
local inspection = require '@lunette-contracts/inspection'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local listeners = require '@lunette-plugins/registration/listeners'
local plain = require './plain'
local timeline = require './timeline'

local service = {}

type Direction = contract.Direction
type Outcome = contract.Outcome
type Readiness = contract.Readiness

export type Hooks = {
  read now: () -> number,
  read limits: timeline.Limits,
  -- Runs after the listeners whenever they run.
  read changed: () -> (),
  -- Shows the user why an undo or a redo stopped.
  read refused: (Direction, string, string) -> (),
}

type Registered = {
  -- The registration sequence, which orders the handlers' settles.
  order: number,
  owner: contract.Owner,
  kind: contract.Kind<unknown>,
  handler: contract.Handler<unknown>,
}

type Prepared = {
  registered: Registered,
  application: contract.Application<unknown>,
  -- The change in the history that the application applies.
  change: timeline.Change,
}

local RECORD_FIELDS: { string } = { 'label', 'changes', 'coalesce' }
local HANDLER_FIELDS: { string } = { 'check', 'apply', 'settle', 'pending' }
local EMPTY: Outcome = table.freeze { kind = 'empty' :: 'empty' }

local function refusedOutcome(label: string, reason: string): Outcome
  return table.freeze { kind = 'refused' :: 'refused', label = label, reason = reason }
end

local function checkKind(kind: unknown, level: number): contract.Kind<unknown>
  local fields = if type(kind) == 'table' then kind :: { [string]: unknown } else nil
  local declared = fields and fields.schema
  if
    not fields
    or type(fields.name) ~= 'string'
    or type(fields.version) ~= 'number'
    or type(declared) ~= 'table'
    or type((declared :: { [string]: unknown }).parse) ~= 'function'
  then
    error('history: a kind is declared with history.kind', level + 1)
  end
  return kind :: contract.Kind<unknown>
end

-- Validates one change of a record and answers it with the values its kind's schema produced.
local function checkChange(change: unknown, index: number): timeline.Change
  if type(change) ~= 'table' then
    error('history: change ' .. index .. ' is made with history.change, not a ' .. type(change), 4)
  end
  local fields = change :: { [string]: unknown }
  local kind = checkKind(fields.kind, 4)
  local subject = fields.subject
  if type(subject) ~= 'string' or subject == '' then
    error('history: change ' .. index .. ' has a subject', 4)
  end
  local values: { [string]: unknown } = {}
  for _, side in { 'before', 'after' } do
    local problem = plain.problem(fields[side])
    if problem then
      error('history: the ' .. side .. ' values of change ' .. index .. ' are not plain data: ' .. problem, 4)
    end
    local ok, parsed = pcall(kind.schema.parse, fields[side], kind.name)
    if not ok then
      error('history: the ' .. side .. ' values of change ' .. index .. ' do not match: ' .. tostring(parsed), 4)
    end
    values[side] = parsed
  end
  return {
    kind = kind.name,
    version = kind.version,
    subject = subject,
    before = values.before,
    after = values.after,
  }
end

local function checkRecord(record: unknown): timeline.Record
  if type(record) ~= 'table' then
    error('history: a record is a table, not a ' .. type(record), 3)
  end
  plugin.rejectUnknownFields('history: a record', record, RECORD_FIELDS, 3)
  local fields = record :: { [string]: unknown }
  if type(fields.label) ~= 'string' or fields.label == '' then
    error('history: a record has a label', 3)
  end
  if fields.coalesce ~= nil and type(fields.coalesce) ~= 'string' then
    error('history: a coalescing key is a string, not a ' .. type(fields.coalesce), 3)
  end
  local given = fields.changes
  if type(given) ~= 'table' or #(given :: { unknown }) == 0 then
    error('history: a record has at least one change', 3)
  end
  local changes: { timeline.Change } = {}
  local seen: { [string]: boolean } = {}
  for index, change in given :: { unknown } do
    local checked = checkChange(change, index)
    local key = checked.kind .. '\0' .. checked.subject
    if seen[key] then
      error('history: a record changes ' .. checked.subject .. ' through ' .. checked.kind .. ' once', 3)
    end
    seen[key] = true
    changes[index] = checked
  end
  return {
    label = fields.label :: string,
    coalesce = fields.coalesce :: string?,
    changes = changes,
  }
end

local function checkReadiness(value: unknown): Readiness
  local fields = if type(value) == 'table' then value :: { [string]: unknown } else nil
  if fields and (fields.kind == 'ready' or fields.kind == 'closed') then
    return value :: Readiness
  elseif fields and fields.kind == 'refused' and type(fields.reason) == 'string' and fields.reason ~= '' then
    return value :: Readiness
  end
  error('history: a check answers history.READY, history.CLOSED, or history.refused(reason)', 0)
end

function service.new(context: plugin.Context, state: timeline.Timeline, hooks: Hooks): contract.Service
  local handlers: { [string]: Registered } = {}
  local changed = listeners.new<<() -> ()>>(context)
  -- An undo or a redo in progress, during which records are suppressed and closures wait for it to finish.
  local busy = false
  -- The handlers are settling before an undo or a redo picks its entry. Records are not suppressed then, because the
  -- settle commits the producer's pending changes, but another undo or redo waits for the one in progress.
  local settling = false
  local sequence = 0
  local closures: { string } = {}

  timeline.bound(state, hooks.limits.capacity)

  local function announce(): ()
    changed:each('history onChanged', function(run: () -> ()): ()
      run()
    end)
    protected.call('history: changed', hooks.changed)
  end

  local function live(registered: Registered): boolean
    return context:active() and context:owns(registered.owner)
  end

  local function prepare(change: timeline.Change, direction: Direction): (Prepared?, Readiness)
    local registered = handlers[change.kind]
    if not registered or not live(registered) then
      return nil, contract.refused('nothing applies ' .. change.kind .. ' changes now')
    end
    local kind = registered.kind
    if kind.version ~= change.version then
      return nil,
        contract.refused(
          'the change is version '
            .. change.version
            .. ' of '
            .. kind.name
            .. ', and its handler applies version '
            .. kind.version
        )
    end
    local values: { [string]: unknown } = {}
    for _, side in { 'before', 'after' } do
      local ok, parsed = pcall(kind.schema.parse, (change :: { [string]: unknown })[side], kind.name)
      if not ok then
        return nil, contract.refused('the change no longer matches ' .. kind.name .. ': ' .. tostring(parsed))
      end
      values[side] = parsed
    end
    local undo = direction == 'undo'
    local application: contract.Application<unknown> = table.freeze {
      direction = direction,
      subject = change.subject,
      from = if undo then values.after else values.before,
      to = if undo then values.before else values.after,
    }
    local readiness: Readiness = contract.READY
    local ok, message = protected.attempt('history: check of a ' .. kind.name .. ' change', function(): ()
      readiness = checkReadiness(registered.handler.check(application))
    end)
    if not ok then
      return nil, contract.refused(message or 'the check raised an error')
    end
    return { registered = registered, application = application, change = change }, readiness
  end

  -- The callback through which a handler reports the values that an applied change settled on. They replace the side
  -- of the change that the application took, so the entry expects them when it applies in the other direction.
  local function settler(item: Prepared): contract.Settled<unknown>
    local kind, change, direction = item.registered.kind, item.change, item.application.direction
    return function(values: unknown): ()
      local problem = plain.problem(values)
      if problem then
        error('history: the settled values of a ' .. kind.name .. ' change are not plain data: ' .. problem, 2)
      end
      local ok, parsed = pcall(kind.schema.parse, values, kind.name)
      if not ok then
        error('history: the settled values of a ' .. kind.name .. ' change do not match: ' .. tostring(parsed), 2)
      end
      if not context:active() or not timeline.holds(state, change) then
        return
      end
      if direction == 'undo' then
        change.before = parsed
      else
        change.after = parsed
      end
      announce()
    end
  end

  local function apply(item: Prepared): (boolean, string?)
    return protected.attempt('history: apply of a ' .. item.registered.kind.name .. ' change', function(): ()
      item.registered.handler.apply(item.application, settler(item))
    end)
  end

  -- Reverses the changes of an entry that applied before one of its changes raised, newest first.
  local function revert(applied: { Prepared }): ()
    for index = #applied, 1, -1 do
      local item = applied[index]
      local application = item.application
      apply {
        registered = item.registered,
        application = table.freeze {
          direction = if application.direction == 'undo' then 'redo' :: 'redo' else 'undo' :: 'undo',
          subject = application.subject,
          from = application.to,
          to = application.from,
        },
        change = item.change,
      }
    end
  end

  -- The live handlers in registration order.
  local function ordered(): { Registered }
    local list: { Registered } = {}
    for _, registered in handlers do
      if live(registered) then
        table.insert(list, registered)
      end
    end
    table.sort(list, function(first: Registered, second: Registered): boolean
      return first.order < second.order
    end)
    return list
  end

  -- Lets every handler that settles commit its pending changes, in registration order. A settle that ends another
  -- handler's owner or registration keeps that handler from settling.
  local function settle(): ()
    for _, registered in ordered() do
      local run = registered.handler.settle
      if run ~= nil and handlers[registered.kind.name] == registered and live(registered) then
        protected.call('history: settle of a ' .. registered.kind.name .. ' handler', run)
      end
    end
  end

  -- The first reason a handler gives for a committed change that it has not recorded yet, in registration order.
  local function held(): string?
    for _, registered in ordered() do
      local ask = registered.handler.pending
      if ask ~= nil and handlers[registered.kind.name] == registered and live(registered) then
        local reason: unknown = nil
        local ok, message = protected.attempt(
          'history: pending of a ' .. registered.kind.name .. ' handler',
          function(): ()
            reason = ask()
          end
        )
        if not ok then
          return message or 'the pending check raised an error'
        elseif reason ~= nil then
          if type(reason) ~= 'string' or reason == '' then
            return 'a pending check answers a reason or nil, not ' .. tostring(reason)
          end
          return reason :: string
        end
      end
    end
    return nil
  end

  -- Checks every change of the next entry and applies them when all are ready. A closed subject's changes are dropped
  -- and the next entry is tried; a refusal stops at the entry.
  local function attempt(direction: Direction): (Outcome, boolean)
    local dropped = false
    while true do
      local entry = timeline.next(state, direction)
      if not entry then
        return EMPTY, dropped
      end
      local prepared: { Prepared } = {}
      local closed: { string } = {}
      local reason: string? = nil
      for _, change in table.clone(entry.changes) do
        local item, readiness = prepare(change, direction)
        if readiness.kind == 'closed' then
          table.insert(closed, change.subject)
        elseif readiness.kind == 'refused' then
          reason = reason or readiness.reason
        elseif item then
          table.insert(prepared, item)
        end
      end
      if #closed > 0 then
        for _, subject in closed do
          dropped = timeline.close(state, subject) or dropped
        end
        continue
      end
      if reason then
        return refusedOutcome(entry.label, reason), dropped
      end
      local applied: { Prepared } = {}
      for _, item in prepared do
        local ok, message = apply(item)
        if not ok then
          revert(applied)
          return refusedOutcome(entry.label, message or 'the change raised an error'), dropped
        end
        table.insert(applied, item)
      end
      timeline.moved(state, direction)
      return table.freeze { kind = 'applied' :: 'applied', label = entry.label }, true
    end
  end

  local function step(direction: Direction): Outcome
    if not context:active() then
      return EMPTY
    end
    if busy or settling then
      local upcoming = timeline.next(state, direction)
      return refusedOutcome(if upcoming then upcoming.label else '', 'another undo or redo is applying')
    end
    settling = true
    local settled, problem = pcall(settle)
    settling = false
    if not settled then
      error(problem, 0)
    end
    if not context:active() then
      return EMPTY
    end
    local reason = held()
    if reason then
      local upcoming = timeline.next(state, direction)
      local label = if upcoming then upcoming.label else ''
      hooks.refused(direction, label, reason)
      return refusedOutcome(label, reason)
    end
    if not context:active() then
      return EMPTY
    end
    busy = true
    local ok, outcome, moved = pcall(attempt, direction)
    busy = false
    local pending = closures
    closures = {}
    for _, subject in pending do
      moved = timeline.close(state, subject) or moved
    end
    if not ok then
      error(outcome, 0)
    end
    if moved then
      announce()
    end
    local result = outcome :: Outcome
    if result.kind == 'refused' then
      hooks.refused(direction, result.label, result.reason)
    end
    return result
  end

  local function view(): contract.View
    local entries: { contract.EntryView } = {}
    local named: { [string]: boolean } = {}
    for index, entry in state.entries do
      local changes: { contract.ChangeView } = {}
      for position, change in entry.changes do
        named[change.kind] = true
        changes[position] = table.freeze {
          kind = change.kind,
          version = change.version,
          subject = change.subject,
          before = change.before,
          after = change.after,
        }
      end
      entries[index] = table.freeze { label = entry.label, coalesce = entry.coalesce, changes = table.freeze(changes) }
    end
    for name, registered in handlers do
      if live(registered) then
        named[name] = true
      end
    end
    local kinds: { contract.KindView } = {}
    for name in named do
      local registered = handlers[name]
      local available = registered ~= nil and live(registered)
      table.insert(
        kinds,
        table.freeze { name = name, available = available, version = if available then registered.kind.version else nil }
      )
    end
    table.sort(kinds, function(first: contract.KindView, second: contract.KindView): boolean
      return first.name < second.name
    end)
    return table.freeze { entries = table.freeze(entries), position = state.position, kinds = table.freeze(kinds) }
  end

  return {
    handle = function<V>(
      _self: contract.Service,
      owner: contract.Owner,
      kind: contract.Kind<V>,
      handler: contract.Handler<V>
    ): plugin.Effect
      context:checkOwner(owner)
      local declared = checkKind(kind, 2)
      if type(handler) ~= 'table' then
        error('history: a handler is a table, not a ' .. type(handler), 2)
      end
      plugin.rejectUnknownFields('history: a handler', handler, HANDLER_FIELDS, 2)
      if type(handler.check) ~= 'function' or type(handler.apply) ~= 'function' then
        error('history: a handler has check and apply functions', 2)
      end
      if handler.settle ~= nil and type(handler.settle) ~= 'function' then
        error('history: a handler settle is a function, not a ' .. type(handler.settle), 2)
      end
      if handler.pending ~= nil and type(handler.pending) ~= 'function' then
        error('history: a handler pending check is a function, not a ' .. type(handler.pending), 2)
      end
      local current = handlers[declared.name]
      if current and live(current) then
        error('history: ' .. plugin.ownerLabel(current.owner) .. ' already handles ' .. declared.name, 2)
      end
      sequence += 1
      local registered: Registered = {
        order = sequence,
        owner = owner,
        kind = declared,
        handler = (handler :: any) :: contract.Handler<unknown>,
      }
      local effect = context:acquire(owner, function(): () -> ()
        handlers[declared.name] = registered
        return function(): ()
          if handlers[declared.name] == registered then
            handlers[declared.name] = nil
            if context:active() then
              announce()
            end
          end
        end
      end)
      announce()
      return effect
    end,
    record = function(_self: contract.Service, owner: contract.Owner, given: contract.Record): contract.Recorded
      context:checkOwner(owner)
      local record = checkRecord(given)
      if busy then
        return 'suppressed'
      end
      local result = timeline.record(state, record, hooks.now(), hooks.limits)
      announce()
      return result
    end,
    close = function(_self: contract.Service, owner: contract.Owner, subject: string): ()
      context:checkOwner(owner)
      if type(subject) ~= 'string' or subject == '' then
        error('history: close names a subject', 2)
      end
      if busy then
        table.insert(closures, subject)
      elseif timeline.close(state, subject) then
        announce()
      end
    end,
    undo = function(_self: contract.Service): Outcome
      return step 'undo'
    end,
    redo = function(_self: contract.Service): Outcome
      return step 'redo'
    end,
    view = function(_self: contract.Service): contract.View
      return view()
    end,
    onChanged = function(_self: contract.Service, owner: contract.Owner, listener: contract.Listener): plugin.Effect
      context:checkOwner(owner)
      listeners.check('history onChanged', listener)
      return changed:add(owner, listener.run)
    end,
    inspect = function(_self: contract.Service): inspection.Snapshot
      local registrations = changed:inspect 'history.onChanged'
      for name, registered in handlers do
        table.insert(
          registrations,
          inspection.registration(
            'handler',
            'history.handle',
            registered.owner,
            name,
            live(registered),
            { version = registered.kind.version }
          )
        )
      end
      return inspection.snapshot(registrations, { entries = #state.entries, position = state.position })
    end,
  }
end

return service
