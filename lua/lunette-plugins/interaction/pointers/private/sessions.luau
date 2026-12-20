-- Owns the manipulation sessions of one interaction provider activation: their start, live application, the commit
-- with its drop, and the cancellation that restores the components a session changed. It also routes keys to the
-- session that holds key routing, and its clock ends sessions whose interactors stayed lost past the grace period,
-- whose coalescing interval passed, or whose targets were hidden. The owner that began a session changes it through
-- its control; every other plugin sees a read-only view.
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local contracts = require '@lunette-contracts/interaction'
local frame = require '@lunette-contracts/frame'
local inspection = require '@lunette-contracts/inspection'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local keyRouting = require './key-routing'
local pipeline = require './pipeline'
local requests = require './requests'
local subspace = require './subspace'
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
  -- Runs when the input methods that drive live sessions change, or whether a session holds key routing. A session
  -- that the keyboard drives, which holds key routing without an interactor, counts as the mouse and keyboard.
  read driven: ({ bindings.Method }, boolean) -> (),
  -- How long, in seconds, a lost interactor stays attached, and how long a coalescing session waits for a step.
  read grace: number,
  read coalescing: number,
}

export type Sessions = {
  read begin: (Owner, contracts.SessionRequest) -> Control?,
  read sessionOf: (Target) -> Session?,
  read addStage: (Owner, contracts.Stage) -> plugin.Effect,
  -- Delivers an attached pointer's update: a dead target cancels, a transform-locked target commits, and otherwise the
  -- mechanism receives the input.
  read drive: (Session, Pointer, contracts.Input, { read [number]: contracts.Surface }) -> (),
  -- An interactor that stops: after the grace period, or at once when it cannot return, the last one commits the
  -- session where it is, and another detaches. An interactor that drives the session again within the grace period
  -- stays attached.
  read lose: (Session, Pointer, boolean) -> (),
  -- Advances the clock by seconds, cancels the sessions of hidden targets, and forgets the consumed keys that the key
  -- state shows released.
  read tick: (number, (KeyCode) -> boolean) -> (),
  -- Answer whether the session that holds key routing, or an earlier one, consumes the event.
  read key: (frame.HostKeyEvent) -> boolean,
  read text: (frame.HostTextEvent) -> boolean,
  -- The mouse and the keyboard stopped reaching lunette, so every session they drive cancels with the source reason.
  read sourceEnded: () -> (),
  -- Commits every coalescing session, so the history sees its change before an undo or a redo.
  read settleCoalescing: () -> (),
  -- The surface was closed or destroyed, so its session cancels with the target reason.
  read surfaceRemoved: (contracts.Surface) -> (),
  -- The surface's transform lock or visibility changed: hiding cancels its session, and a lock commits it.
  read surfaceChanged: (contracts.Surface) -> (),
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
  subspace: contracts.Subspace,
  effect: plugin.Effect?,
  keyRouting: boolean,
  coalesce: boolean,
  -- Seconds since the last proposal of a coalescing session.
  idle: number,
  -- Seconds since each lost interactor last drove the session.
  lost: { [Pointer]: number },
}

local EMPTY: { read [number]: Pointer } = table.freeze({} :: { Pointer })
local METHODS: { [contracts.InteractorKind]: bindings.Method } = {
  controller = 'controllers',
  hand = 'hands',
  mouse = 'keyboardMouse',
}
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
  local routing = keyRouting.new()
  -- The session that holds key routing.
  local routed: Record? = nil
  -- What `driven` last reported, so a change is reported once.
  local reported = ''

  local function report(): ()
    local methods: { bindings.Method } = {}
    for _, record in records do
      local method: bindings.Method? = if record.kind
        then METHODS[record.kind]
        elseif record.keyRouting then 'keyboardMouse'
        else nil
      if record.live and method and not table.find(methods, method) then
        methods[#methods + 1] = method
      end
    end
    table.sort(methods)
    local summary = table.concat(methods, ' ') .. (if routed then ' routed' else '')
    if summary ~= reported then
      reported = summary
      host.driven(methods, routed ~= nil)
    end
  end

  local function finish(record: Record): ()
    record.live = false
    byKey[record.key] = nil
    byView[record.view] = nil
    if routed == record then
      routed, routing.holder = nil, nil
    end
    table.clear(record.lost)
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
    report()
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

  -- Answers whether the session survives its target's state: a hidden target cancels it with the hidden reason, a dead
  -- one with the target reason, and a transform lock commits it where the user stopped it. A toolkit surface is dead
  -- while it is hidden, so hiding is checked first.
  local function settle(record: Record): boolean
    if not record.live or record.ending then
      return false
    elseif record.target.hidden then
      cancel(record, 'hidden')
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
      record.idle = 0
      if not ok then
        error(result, 0)
      elseif result then
        record.last = result
      end
    end
    return targetState.pick(record.last, targetState.ALL)
  end

  local function holderOf(record: Record): keyRouting.Holder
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

  -- Answers whether key routing is free, after committing a coalescing session that holds it.
  local function keysFree(): boolean
    local holder = routed
    if holder and holder.live and holder.coalesce and not holder.ending then
      commit(holder)
    end
    return routed == nil
  end

  local function route(record: Record): ()
    record.keyRouting = true
    routed = record
    routing.holder = holderOf(record)
  end

  local function refresh(record: Record): ()
    record.interactorView = table.freeze(table.clone(record.interactors))
  end

  local function detach(record: Record, pointer: Pointer): boolean
    local index = table.find(record.interactors, pointer)
    if not record.live or index == nil then
      return false
    end
    record.lost[pointer] = nil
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
    -- Every session that the mouse drives holds key routing, so the modifiers of its gesture reach it.
    if kind == 'mouse' and not record.keyRouting then
      if not keysFree() or not record.live or record.ending or host.kindOf(pointer) == nil then
        return false
      end
      route(record)
    end
    local first = record.kind == nil
    record.kind = kind
    table.insert(record.interactors, pointer)
    refresh(record)
    local bound = host.bind(pointer, record.view)
    if bound and record.live then
      report()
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

  -- Tracking loss commits rather than cancels, so the target stays where the user last placed it.
  local function expire(record: Record, pointer: Pointer): ()
    if not record.live or record.ending or not table.find(record.interactors, pointer) then
      return
    end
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

  local function lose(record: Record, pointer: Pointer, immediate: boolean): ()
    if not record.live or record.ending or not table.find(record.interactors, pointer) then
      return
    end
    if immediate then
      expire(record, pointer)
    elseif record.lost[pointer] == nil then
      record.lost[pointer] = 0
    end
  end

  -- Advances one live session by seconds: its lost interactors past the grace period expire, and a coalescing session
  -- without a step for the coalescing interval commits.
  local function advance(record: Record, dt: number): ()
    if not settle(record) then
      return
    end
    for pointer, elapsed in table.clone(record.lost) do
      if record.lost[pointer] ~= nil then
        local total = elapsed + dt
        if total >= host.grace then
          record.lost[pointer] = nil
          expire(record, pointer)
          if not record.live then
            return
          end
        else
          record.lost[pointer] = total
        end
      end
    end
    if record.coalesce and record.live and not record.ending then
      record.idle += dt
      if record.idle >= host.coalescing then
        commit(record)
      end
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
      keyRouting = function(current: Record): unknown
        return current.keyRouting
      end,
      subspace = function(current: Record): unknown
        return current.subspace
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
        local list = requests.constraints(constraints, 'setConstraints')
        record.constraints, record.subspace = list, subspace.of(list)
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
  -- The live session of a target, after ending one whose target has been hidden or has died.
  local function current(key: unknown): Record?
    local record = byKey[key]
    if record and (record.target.hidden or record.target.dead) then
      settle(record)
      return nil
    end
    return record
  end

  -- Answers whether a target is free for a new session, after committing a coalescing session on it.
  local function free(key: unknown): boolean
    local record = current(key)
    if record and record.coalesce and not record.ending then
      commit(record)
      record = current(key)
    end
    return record == nil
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
    local function refused(): boolean
      return target.dead or target.hidden or target.transformLocked
    end
    if refused() or not free(key) then
      return nil
    end
    local kind = if interactor ~= nil then host.kindOf(interactor) else nil
    if interactor ~= nil and kind == nil then
      return nil
    end
    local wantsKeys = request.keyRouting == true or kind == 'mouse'
    if wantsKeys and not keysFree() then
      return nil
    end
    local start = targetState.pick(targetState.checked(target:state(), "a target's state"), targetState.ALL)
    if refused() or current(key) or (wantsKeys and routed ~= nil) then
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
      subspace = subspace.of(constraints),
      effect = nil,
      keyRouting = false,
      coalesce = request.coalesce == true,
      idle = 0,
      lost = {},
    }
    record.view, record.control = handles(record)
    byKey[key] = record
    byView[record.view] = record
    records[#records + 1] = record
    if wantsKeys then
      route(record)
    end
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
    report()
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
      record.lost[pointer] = nil
      local onInput = record.request.onInput
      if onInput then
        protected.call('interaction: session input', function(): ()
          onInput(record.control, pointer, frame, offered)
        end)
      end
    end,
    lose = function(session: Session, pointer: Pointer, immediate: boolean): ()
      local record = byView[session]
      if record then
        lose(record, pointer, immediate)
      end
    end,
    tick = function(dt: number, isDown: (KeyCode) -> boolean): ()
      keyRouting.released(routing, isDown)
      for _, record in table.clone(records) do
        advance(record, dt)
      end
    end,
    key = function(event: frame.HostKeyEvent): boolean
      -- A burst of wheel notches holds key routing, so a key typed after it, such as a chord that undoes, commits the
      -- burst and then reaches the bindings broker and the focused route.
      local holder = routed
      if holder and holder.coalesce and holder.live and not holder.ending and not keyRouting.modifier(event.key) then
        commit(holder)
      end
      return keyRouting.key(routing, event)
    end,
    text = function(event: frame.HostTextEvent): boolean
      return keyRouting.text(routing, event)
    end,
    sourceEnded = function(): ()
      for _, record in table.clone(records) do
        if record.kind == 'mouse' or record.keyRouting then
          cancel(record, 'source')
        end
      end
    end,
    settleCoalescing = function(): ()
      for _, record in table.clone(records) do
        if record.coalesce and record.live and not record.ending then
          commit(record)
        end
      end
    end,
    surfaceRemoved = function(surface: contracts.Surface): ()
      local record = byKey[surface]
      if record then
        cancel(record, 'target')
      end
    end,
    surfaceChanged = function(surface: contracts.Surface): ()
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
        local details: { [string]: string | number | boolean } = {
          interactors = #record.interactors,
          keyRouting = record.keyRouting,
          coalesce = record.coalesce,
        }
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
