-- Owns the manipulation sessions of one interaction provider activation: their start, their interactors, and their
-- live application through the constraint stages. Endings own the commit with its drop and the cancellation that
-- restores the components a session changed, routing owns key routing, and coalescing owns the interval that commits a
-- burst. Its clock ends sessions whose interactors stayed lost past the grace period, whose coalescing interval passed,
-- or whose targets were hidden. The owner that began a session changes it through its control; every other plugin sees
-- a read-only view.
local plugin = require '@lunette-plugin'
local contracts = require '@lunette-contracts/interaction'
local frame = require '@lunette-contracts/frame'
local inspection = require '@lunette-contracts/inspection'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local pipeline = require './pipeline'
local requests = require './requests'
local subspace = require './subspace'
local targetState = require './target-state'
local groupTarget = require './group-target'
local state = require '@self/state'
local endings = require '@self/endings'
local routing = require '@self/routing'
local coalescing = require '@self/coalescing'

local sessions = {}

type Owner = contracts.Owner
type Pointer = contracts.Pointer
type Session = contracts.Session
type Control = contracts.SessionControl
type Target = contracts.Target
type TargetState = contracts.TargetState
type Constraint = contracts.Constraint
type Record = state.Record

export type Host = state.Host
export type Change = state.Change

export type Sessions = {
  read groupTarget: ({ read [number]: Target }, vector?) -> Target?,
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
  -- Advances the clock by seconds, cancels the sessions of hidden targets, and publishes the waiting resizes whose
  -- clients committed or whose deadline passed.
  read tick: (number) -> (),
  -- Answer whether the session that holds key routing consumes the event.
  read key: (frame.HostKeyEvent) -> boolean,
  read text: (frame.HostTextEvent) -> boolean,
  -- The mouse and the keyboard stopped reaching lunette, so every session they drive cancels with the source reason.
  read sourceEnded: () -> (),
  -- Commits every coalescing session, so the history sees its change before an undo or a redo.
  read settleCoalescing: () -> (),
  -- Answers whether a commit on the target waits for its client to commit a requested content size, or, without a
  -- target, whether a commit waits whose change the history has not recorded yet.
  read waiting: (Target?) -> boolean,
  -- Runs once the target's waiting commit publishes, with the target's state then, or at once without one.
  read settled: (Target, (contracts.TargetState) -> ()) -> (),
  -- Publishes every waiting commit at once, such as when the provider stops.
  read flush: () -> (),
  -- The surface was closed or destroyed, so its session cancels with the target reason.
  read surfaceRemoved: (contracts.Surface) -> (),
  -- The surface's transform lock or visibility changed: hiding cancels its session, and a lock commits it.
  read surfaceChanged: (contracts.Surface) -> (),
  read cancelAll: (contracts.SessionCancelReason) -> (),
  read inspect: () -> { inspection.Registration },
}

local EMPTY: { read [number]: Pointer } = table.freeze({} :: { Pointer })
local KINDS: { [contracts.ProposalKind]: boolean } = { motion = true, exact = true, restore = true }

function sessions.new(host: Host): Sessions
  local current = state.new(host)
  local context = current.context

  local function propose(record: Record, proposal: TargetState, given: contracts.ProposalKind?): TargetState
    if record.proposing then
      error('interaction: a session cannot propose while its own proposal runs', 3)
    end
    local kind: contracts.ProposalKind = given or 'motion'
    if not KINDS[kind] then
      error('interaction: a proposal is a motion, exact, or restore proposal, not ' .. tostring(kind), 3)
    end
    targetState.checked(proposal, 'a proposal')
    if endings.settle(current, record) then
      local target = record.target
      local function live(): boolean
        return record.live and not record.ending and endings.settle(current, record)
      end
      record.proposing = true
      local ok, result, shaped = pcall(pipeline.propose, {
        session = record.view,
        target = target,
        reference = record.reference,
        anchor = record.anchor,
        touched = record.touched,
        kind = kind,
        constraints = table.clone(record.constraints),
        stages = current.stages:list(),
        live = live,
      }, proposal)
      record.proposing = false
      record.idle = 0
      if not ok then
        error(result, 0)
      elseif result then
        record.last = result
        if shaped then
          record.reference = result
        end
        if record.live and current.host.observed() then
          current.host.hover(record.view, targetState.pick(result, targetState.ALL))
        end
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
      if not routing.free(current) or not record.live or record.ending or host.kindOf(pointer) == nil then
        return false
      end
      routing.route(current, record)
    end
    local first = record.kind == nil
    record.kind = kind
    table.insert(record.interactors, pointer)
    refresh(record)
    local bound = host.bind(pointer, record.view)
    if bound and record.live then
      state.report(current)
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
      endings.commit(current, record)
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
    if not endings.settle(current, record) then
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
    coalescing.advance(current, record, dt)
  end

  local function handles(record: Record): (Session, Control)
    local readable: { [string]: (Record) -> unknown } = {
      target = function(given: Record): unknown
        return given.target
      end,
      live = function(given: Record): unknown
        return given.live
      end,
      kind = function(given: Record): unknown
        return given.kind
      end,
      -- A copy, so a reader cannot change what a cancellation restores.
      start = function(given: Record): unknown
        return targetState.pick(given.start, targetState.ALL)
      end,
      interactors = function(given: Record): unknown
        return given.interactorView
      end,
      keyRouting = function(given: Record): unknown
        return given.keyRouting
      end,
      subspace = function(given: Record): unknown
        return given.subspace
      end,
      edges = function(given: Record): unknown
        local edges = given.request.edges
        return if edges then table.freeze { horizontal = edges.horizontal, vertical = edges.vertical } else nil
      end,
      chosenBy = function(given: Record): unknown
        return given.request.chosenBy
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
      holdOpen = function(_self: Control, held: boolean): ()
        if type(held) ~= 'boolean' then
          error('interaction: holdOpen takes a boolean, not a ' .. type(held), 2)
        end
        if record.live and record.coalesce and record.heldOpen ~= held then
          record.heldOpen, record.idle = held, 0
        end
      end,
      commit = function(_self: Control): boolean
        return endings.commit(current, record)
      end,
      cancel = function(_self: Control, reason: contracts.SessionCancelReason): boolean
        return endings.cancel(current, record, reason)
      end,
    }
    return session, control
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
    local key = state.keyOf(target)
    local group = current.groups[target]
    local keys = { key }
    if group then
      for _, member in target.members or {} do
        keys[#keys + 1] = state.keyOf(member)
      end
    end
    local function refused(): boolean
      return target.dead or target.hidden or target.transformLocked
    end
    if refused() then
      return nil
    end
    for _, held in keys do
      if not coalescing.free(current, held) then
        return nil
      end
      -- A pending resize is published first, so its entry precedes this session's.
      endings.flush(current, held)
    end
    local kind = if interactor ~= nil then host.kindOf(interactor) else nil
    if interactor ~= nil and kind == nil then
      return nil
    end
    local wantsKeys = request.keyRouting == true or kind == 'mouse'
    if wantsKeys and not routing.free(current) then
      return nil
    end
    local start = targetState.pick(targetState.checked(target:state(), "a target's state"), targetState.ALL)
    if refused() or (wantsKeys and current.routed ~= nil) then
      return nil
    end
    for _, held in keys do
      if current.byKey[held] then
        return nil
      end
    end
    if group then
      start = group.start()
    end
    local record: Record = {
      control = nil :: any,
      view = nil :: any,
      owner = owner,
      target = target,
      key = key,
      keys = {},
      group = group,
      request = request,
      live = true,
      ending = false,
      proposing = false,
      kind = nil,
      start = start,
      last = targetState.pick(start, targetState.ALL),
      reference = start,
      anchor = targetState.anchor(target, start, request.edges),
      touched = {},
      interactors = {},
      interactorView = EMPTY,
      constraints = constraints,
      subspace = subspace.of(constraints),
      effect = nil,
      keyRouting = false,
      coalesce = request.coalesce == true,
      idle = 0,
      heldOpen = false,
      lost = {},
    }
    record.view, record.control = handles(record)
    for _, held in keys do
      record.keys[held] = true
      current.byKey[held] = record
    end
    current.byView[record.view] = record
    current.records[#current.records + 1] = record
    if wantsKeys then
      routing.route(current, record)
    end
    local effect = context:acquire(owner, function(): () -> ()
      return function(): ()
        record.effect = nil
        endings.cancel(current, record, 'owner', true)
      end
    end)
    if record.live then
      record.effect = effect
    end
    if interactor ~= nil and not attach(record, interactor) then
      if record.live then
        record.ending = true
        endings.finish(current, record)
      end
      return nil
    end
    state.report(current)
    return if record.live then record.control else nil
  end

  return {
    groupTarget = function(given: { read [number]: Target }, pivot: vector?): Target?
      if pivot ~= nil then
        assert(
          typeof(pivot) == 'vector' and vector.magnitude(pivot) < math.huge,
          'interaction: a group pivot is a finite vector'
        )
      end
      if type(given) ~= 'table' or #given < (if pivot then 1 else 2) then
        return nil
      end
      local members: { Target } = {}
      local seen: { [unknown]: boolean } = {}
      for _, candidate in given do
        local member = requests.target(candidate)
        local key = state.keyOf(member)
        if
          seen[key]
          or member.members
          or member.dead
          or member.hidden
          or member.transformLocked
          or not member.supports.pose
          or not member:state().pose
        then
          return nil
        end
        seen[key] = true
        members[#members + 1] = member
      end
      local target, group = groupTarget.new(table.freeze(members), pivot)
      current.groups[target] = group
      return target
    end,
    begin = begin,
    sessionOf = function(target: Target): Session?
      if type(target) ~= 'table' then
        error('interaction: sessionOf takes a target, not a ' .. type(target), 3)
      end
      local record = coalescing.current(current, state.keyOf(target))
      if record then
        return record.view
      end
      for _, member in target.members or {} do
        local held = coalescing.current(current, state.keyOf(member))
        if held then
          return held.view
        end
      end
      return nil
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
      return current.stages:add(owner, stage)
    end,
    drive = function(
      session: Session,
      pointer: Pointer,
      input: contracts.Input,
      offered: { read [number]: contracts.Surface }
    ): ()
      local record = current.byView[session]
      if not record or not endings.settle(current, record) then
        return
      end
      record.lost[pointer] = nil
      local onInput = record.request.onInput
      if onInput then
        protected.call('interaction: session input', function(): ()
          onInput(record.control, pointer, input, offered)
        end)
      end
    end,
    lose = function(session: Session, pointer: Pointer, immediate: boolean): ()
      local record = current.byView[session]
      if record then
        lose(record, pointer, immediate)
      end
    end,
    tick = function(dt: number): ()
      for _, record in table.clone(current.records) do
        advance(record, dt)
      end
      endings.advance(current, dt)
    end,
    key = function(event: frame.HostKeyEvent): boolean
      return routing.key(current, event)
    end,
    text = function(event: frame.HostTextEvent): boolean
      return routing.text(current, event)
    end,
    sourceEnded = function(): ()
      routing.sourceEnded(current)
    end,
    settleCoalescing = function(): ()
      coalescing.settle(current)
    end,
    waiting = function(target: Target?): boolean
      return endings.waiting(current, if target then state.keyOf(target) else nil)
    end,
    settled = function(target: Target, run: (contracts.TargetState) -> ()): ()
      endings.settled(current, state.keyOf(target), target, run)
    end,
    flush = function(): ()
      endings.flush(current)
    end,
    surfaceRemoved = function(surface: contracts.Surface): ()
      local record = current.byKey[surface]
      if record then
        if record.group then
          endings.settle(current, record, surface)
        else
          endings.cancel(current, record, 'target')
        end
      end
    end,
    surfaceChanged = function(surface: contracts.Surface): ()
      local record = current.byKey[surface]
      if record then
        endings.settle(current, record)
      end
    end,
    cancelAll = function(reason: contracts.SessionCancelReason): ()
      for _, record in table.clone(current.records) do
        endings.cancel(current, record, reason)
      end
    end,
    inspect = function(): { inspection.Registration }
      local result: { inspection.Registration } = {}
      for _, record in current.records do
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
      for position, entry in current.stages:list() do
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
