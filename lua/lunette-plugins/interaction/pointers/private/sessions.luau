-- Owns the manipulation sessions of one interaction provider activation: their start, live application, the commit
-- with its drop, and the cancellation that restores the components a session changed. The owner that began a session
-- changes it through its control; every other plugin sees a read-only view.
local plugin = require '@lunette-plugin'
local contracts = require '@lunette-contracts/interaction'
local inspection = require '@lunette-contracts/inspection'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local pipeline = require './pipeline'
local requests = require './requests'
local targetState = require './target-state'

local sessions = {}

type Owner = contracts.Owner
type Pointer = contracts.Pointer
type Session = contracts.Session
type Control = contracts.SessionControl
type Target = contracts.Target
type TargetState = contracts.TargetState
type Component = contracts.Component
type Constraint = contracts.Constraint

-- What sessions need from the pointers of the same activation.
export type Host = {
  read context: plugin.Context,
  -- The kind of a live pointer of this activation that has no session, or nil for any other pointer.
  read kindOf: (Pointer) -> contracts.InteractorKind?,
  -- Binds a pointer to the session and cancels its gestures, answering whether the pointer stayed live and bound.
  read bind: (Pointer, Session) -> boolean,
  read unbind: (Pointer) -> (),
  read dropped: (contracts.Surface) -> (),
  -- Runs after a session that changed its target commits, with the changed components' values at its start and at
  -- the commit.
  read committed: (Target, { read before: TargetState, read after: TargetState }) -> (),
}

export type Sessions = {
  read begin: (Owner, contracts.SessionRequest) -> Control?,
  read sessionOf: (Target) -> Session?,
  read addStage: (Owner, contracts.Stage) -> plugin.Effect,
  -- Delivers an attached pointer's update: a dead target cancels, a transform-locked target commits, and otherwise the
  -- mechanism receives the input.
  read drive: (Session, Pointer, contracts.Input, { read [number]: contracts.Surface }) -> (),
  -- An interactor that stops: the last one commits the session where it is, and another detaches.
  read lose: (Session, Pointer) -> (),
  -- The surface was closed or destroyed, so its session cancels with the target reason.
  read surfaceRemoved: (contracts.Surface) -> (),
  -- The surface's transform lock changed; a lock commits its session.
  read surfaceLocked: (contracts.Surface) -> (),
  read cancelAll: (contracts.SessionCancelReason) -> (),
  read inspect: () -> { inspection.Registration },
}

type Record = {
  control: Control,
  view: Session,
  owner: Owner,
  target: Target,
  -- What identifies the target: its surface where it has one.
  key: unknown,
  request: contracts.SessionRequest,
  live: boolean,
  ending: boolean,
  proposing: boolean,
  kind: contracts.InteractorKind?,
  start: TargetState,
  last: TargetState,
  touched: { [Component]: boolean },
  interactors: { Pointer },
  interactorView: { read [number]: Pointer },
  constraints: { Constraint },
  effect: plugin.Effect?,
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
local KINDS: { [contracts.ProposalKind]: boolean } = { motion = true, exact = true, restore = true }

-- Every target of one surface is identified by that surface, so two adapters of it share one session.
local function keyOf(target: Target): unknown
  return target.surface or target
end

function sessions.new(host: Host): Sessions
  local context = host.context
  local records: { Record } = {}
  local byKey: { [unknown]: Record } = {}
  local byView: { [Session]: Record } = {}
  local stages = plugin.ordered<<contracts.Stage>>(context)

  local function finish(record: Record): ()
    record.live = false
    byKey[record.key] = nil
    byView[record.view] = nil
    local index = table.find(records, record)
    if index then
      table.remove(records, index)
    end
    local interactors = record.interactors
    record.interactors, record.interactorView = {}, EMPTY
    for _, pointer in interactors do
      host.unbind(pointer)
    end
    local effect = record.effect
    record.effect = nil
    if effect then
      effect:dispose()
    end
  end

  local function notify(record: Record, ending: contracts.Ending): ()
    local onEnded = record.request.onEnded
    if onEnded and context:owns(record.owner) then
      protected.call('interaction: session ended', function(): ()
        onEnded(record.control, ending)
      end)
    end
  end

  local function cancel(record: Record, reason: contracts.SessionCancelReason, quiet: boolean?): boolean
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
    finish(record)
    if not quiet then
      notify(record, table.freeze { kind = 'cancel' :: 'cancel', reason = reason })
    end
    if not ok then
      error(failure, 0)
    end
    return true
  end

  local function commit(record: Record): boolean
    if not record.live or record.ending then
      return false
    end
    local target = record.target
    if target.dead then
      return cancel(record, 'target')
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
        host.dropped(surface)
      end
      finish(record)
      local ending = table.freeze {
        kind = 'commit' :: 'commit',
        before = targetState.pick(record.start, names),
        after = targetState.pick(after, names),
        changed = table.freeze(changed),
      }
      if #changed > 0 then
        host.committed(target, ending)
      end
      notify(record, ending)
    end)
    if record.live then
      finish(record)
    end
    if not ok then
      error(failure, 0)
    end
    return true
  end

  -- Answers whether the session survives its target's state: a dead target cancels it, and a transform lock commits
  -- it where the user stopped it.
  local function settle(record: Record): boolean
    if not record.live or record.ending then
      return false
    elseif record.target.dead then
      cancel(record, 'target')
      return false
    elseif record.target.transformLocked then
      commit(record)
      return false
    end
    return true
  end

  local function propose(record: Record, proposal: TargetState, given: contracts.ProposalKind?): TargetState
    if record.proposing then
      error('interaction: a session cannot propose while its own proposal runs', 3)
    end
    local kind: contracts.ProposalKind = given or 'motion'
    if not KINDS[kind] then
      error('interaction: a proposal is a motion, exact, or restore proposal, not ' .. tostring(kind), 3)
    end
    targetState.checked(proposal, 'a proposal')
    if settle(record) then
      local target = record.target
      local function live(): boolean
        return record.live and not record.ending and not target.dead
      end
      record.proposing = true
      local ok, result = pcall(pipeline.propose, {
        session = record.view,
        target = target,
        touched = record.touched,
        kind = kind,
        constraints = table.clone(record.constraints),
        stages = stages:list(),
        live = live,
      }, proposal)
      record.proposing = false
      if not ok then
        error(result, 0)
      elseif result then
        record.last = result
      end
    end
    return targetState.pick(record.last, targetState.ALL)
  end

  local function refresh(record: Record): ()
    record.interactorView = table.freeze(table.clone(record.interactors))
  end

  local function detach(record: Record, pointer: Pointer): boolean
    local index = table.find(record.interactors, pointer)
    if not record.live or index == nil then
      return false
    end
    table.remove(record.interactors, index)
    refresh(record)
    host.unbind(pointer)
    return true
  end

  local function attach(record: Record, pointer: Pointer): boolean
    if not record.live or record.ending then
      return false
    end
    local kind = host.kindOf(pointer)
    if kind == nil or (record.kind ~= nil and record.kind ~= kind) then
      return false
    end
    local first = record.kind == nil
    record.kind = kind
    table.insert(record.interactors, pointer)
    refresh(record)
    local bound = host.bind(pointer, record.view)
    if bound and record.live then
      return true
    end
    if record.live then
      detach(record, pointer)
      if first and #record.interactors == 0 then
        record.kind = nil
      end
    end
    return false
  end

  local function lose(record: Record, pointer: Pointer): ()
    if not record.live or record.ending or not table.find(record.interactors, pointer) then
      return
    end
    -- Tracking loss commits rather than cancels, so the target stays where the user last placed it.
    if #record.interactors <= 1 then
      commit(record)
      return
    end
    detach(record, pointer)
    local onDetached = record.request.onDetached
    if onDetached and context:owns(record.owner) then
      protected.call('interaction: session interactor detached', function(): ()
        onDetached(record.control, pointer)
      end)
    end
  end

  local function handles(record: Record): (Session, Control)
    local readable: { [string]: (Record) -> unknown } = {
      target = function(current: Record): unknown
        return current.target
      end,
      live = function(current: Record): unknown
        return current.live
      end,
      kind = function(current: Record): unknown
        return current.kind
      end,
      -- A copy, so a reader cannot change what a cancellation restores.
      start = function(current: Record): unknown
        return targetState.pick(current.start, targetState.ALL)
      end,
      interactors = function(current: Record): unknown
        return current.interactorView
      end,
    }
    local view = setmetatable({}, {
      __index = function(_view: unknown, key: unknown): unknown
        local read = if type(key) == 'string' then readable[key] else nil
        return if read then read(record) else nil
      end,
      __newindex = function(_view: unknown, key: unknown): ()
        error('interaction: a session is read-only, so ' .. tostring(key) .. ' cannot be assigned', 2)
      end,
    })
    local session = (view :: any) :: Session
    local control: Control = table.freeze {
      session = session,
      propose = function(_self: Control, proposal: TargetState, kind: contracts.ProposalKind?): TargetState
        return propose(record, proposal, kind)
      end,
      attach = function(_self: Control, pointer: Pointer): boolean
        return attach(record, pointer)
      end,
      detach = function(_self: Control, pointer: Pointer): boolean
        return detach(record, pointer)
      end,
      setConstraints = function(_self: Control, constraints: { read [number]: Constraint }): ()
        record.constraints = requests.constraints(constraints, 'setConstraints')
      end,
      commit = function(_self: Control): boolean
        return commit(record)
      end,
      cancel = function(_self: Control, reason: contracts.SessionCancelReason): boolean
        return cancel(record, reason)
      end,
    }
    return session, control
  end

  -- The live session of a target, after cancelling one whose target has died.
  local function current(key: unknown): Record?
    local record = byKey[key]
    if record and record.target.dead then
      cancel(record, 'target')
      return nil
    end
    return record
  end

  local function begin(owner: Owner, given: contracts.SessionRequest): Control?
    -- The provider's own context begins the sessions that apply history entries.
    if owner ~= context then
      context:checkOwner(owner)
    end
    local request = requests.request(given)
    local target = requests.target(request.target)
    local constraints = if request.constraints == nil then {} else requests.constraints(request.constraints, 'begin')
    local interactor = request.interactor
    local key = keyOf(target)
    if target.dead or target.transformLocked or current(key) then
      return nil
    end
    if interactor ~= nil and host.kindOf(interactor) == nil then
      return nil
    end
    local start = targetState.pick(targetState.checked(target:state(), "a target's state"), targetState.ALL)
    if target.dead or target.transformLocked or current(key) then
      return nil
    end
    local record: Record = {
      control = nil :: any,
      view = nil :: any,
      owner = owner,
      target = target,
      key = key,
      request = request,
      live = true,
      ending = false,
      proposing = false,
      kind = nil,
      start = start,
      last = targetState.pick(start, targetState.ALL),
      touched = {},
      interactors = {},
      interactorView = EMPTY,
      constraints = constraints,
      effect = nil,
    }
    record.view, record.control = handles(record)
    byKey[key] = record
    byView[record.view] = record
    records[#records + 1] = record
    local effect = context:acquire(owner, function(): () -> ()
      return function(): ()
        record.effect = nil
        cancel(record, 'owner', true)
      end
    end)
    if record.live then
      record.effect = effect
    end
    if interactor ~= nil and not attach(record, interactor) then
      if record.live then
        record.ending = true
        finish(record)
      end
      return nil
    end
    return if record.live then record.control else nil
  end

  return {
    begin = begin,
    sessionOf = function(target: Target): Session?
      if type(target) ~= 'table' then
        error('interaction: sessionOf takes a target, not a ' .. type(target), 3)
      end
      local record = current(keyOf(target))
      return if record then record.view else nil
    end,
    addStage = function(owner: Owner, stage: contracts.Stage): plugin.Effect
      context:checkOwner(owner)
      if type(stage) ~= 'table' then
        error('interaction: addStage takes a stage table, not a ' .. type(stage), 3)
      end
      plugin.rejectUnknownFields('interaction: addStage', stage, { 'kind', 'run' }, 3)
      if stage.kind ~= 'constraint' and stage.kind ~= 'assist' then
        error('interaction: a stage is a constraint or an assist, not ' .. tostring(stage.kind), 3)
      end
      if type(stage.run) ~= 'function' then
        error('interaction: a stage has a run function', 3)
      end
      return stages:add(owner, stage)
    end,
    drive = function(
      session: Session,
      pointer: Pointer,
      frame: contracts.Input,
      offered: { read [number]: contracts.Surface }
    ): ()
      local record = byView[session]
      if not record or not settle(record) then
        return
      end
      local onInput = record.request.onInput
      if onInput then
        protected.call('interaction: session input', function(): ()
          onInput(record.control, pointer, frame, offered)
        end)
      end
    end,
    lose = function(session: Session, pointer: Pointer): ()
      local record = byView[session]
      if record then
        lose(record, pointer)
      end
    end,
    surfaceRemoved = function(surface: contracts.Surface): ()
      local record = byKey[surface]
      if record then
        cancel(record, 'target')
      end
    end,
    surfaceLocked = function(surface: contracts.Surface): ()
      local record = byKey[surface]
      if record then
        settle(record)
      end
    end,
    cancelAll = function(reason: contracts.SessionCancelReason): ()
      for _, record in table.clone(records) do
        cancel(record, reason)
      end
    end,
    inspect = function(): { inspection.Registration }
      local result: { inspection.Registration } = {}
      for _, record in records do
        local details: { [string]: string | number | boolean } = { interactors = #record.interactors }
        if record.kind then
          details.kind = record.kind
        end
        result[#result + 1] =
          inspection.registration('session', 'interaction.begin', record.owner, nil, record.live, details)
      end
      for position, entry in stages:list() do
        result[#result + 1] = inspection.registration(
          'stage',
          'interaction.addStage',
          entry.owner,
          nil,
          entry.active and context:owns(entry.owner),
          { kind = entry.value.kind, position = position }
        )
      end
      return result
    end,
  }
end

return sessions
