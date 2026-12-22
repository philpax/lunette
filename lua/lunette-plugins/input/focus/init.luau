-- Owns the current keyboard route, independent native seat authority, and routed input sources.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local inspection = require '@lunette-contracts/inspection'
local panels = require '@lunette-contracts/panels'
local vocabulary = require '@lunette-contracts/vocabulary'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local listeners = require '@lunette-plugins/registration/listeners'
local routes = require '@self/private/routes'
local validation = require '@self/private/validation'
local routing = require '@self/private/routing'
local source = require '@self/private/source'
local physical = require '@self/private/source-physical'
local config = require '@self/config'

export type Config = config.Config
export type Settings = config.Settings
export type Service = contract.Service

type Entry = {
  target: contract.Target?,
  owner: contract.Owner,
  handle: contract.TargetHandle,
  effect: plugin.Effect?,
  dead: boolean,
  seatId: number?,
}

-- What a transition does to the entry: `focus` and `follow` give it focus, by the user's or a program's choice or because
-- a pointer moved onto it, and `blur` ends its focus.
type Operation = 'focus' | 'follow' | 'blur'

local function create(context: plugin.Context, settings: Settings): Service
  lunette.setKeyRepeat { delay = settings.repeatDelay, rate = settings.repeatRate }
  local repeating: routing.Repeat = { delay = settings.repeatDelay, rate = settings.repeatRate }
  local state = routes.new()
  local entries: { [contract.TargetHandle]: Entry } = {}
  -- What the service asks of each live source, under the source itself. A virtual source repeats its held key on each
  -- update, and a physical source leads the held modifiers onto a sink.
  type Made = {
    read owner: contract.Owner,
    read reset: () -> boolean,
    read destroy: () -> boolean,
    read tick: ((number) -> ())?,
    read lead: ((lunette.Sink) -> ())?,
  }
  local sources: { Made } = {}
  local heard = listeners.new<<(contract.Change) -> ()>>(context)
  local recentSeat: lunette.Seat? = nil
  local failed = false
  local stopped = false
  local panelService: panels.Service? = nil
  local detaching = false
  local sweeping = false
  local sweepAgain = false
  local withdrawing = 0
  local lockQueryFailed = false
  local revoked: { [Entry]: boolean } = {}
  -- The local targets that `follow` took focus from, the latest last.
  local suspended: { Entry } = {}
  local sweepSafely: () -> ()

  local function eligible(entry: Entry): boolean
    local target = entry.target
    if not target then
      return false
    end
    if target.kind == 'local' then
      return true
    end
    if detaching or revoked[entry] or lockQueryFailed or target.sink.dead or (target.seat and target.seat.dead) then
      return false
    end
    local connected = panelService
    if connected then
      local ok, locked = pcall(function(): boolean
        return connected:isInputLocked(target.sink)
      end)
      if not ok then
        lockQueryFailed, state.failed = true, true
        protected.call('focus: panel lock eligibility', function(): ()
          error(locked, 0)
        end)
        return false
      end
      return not locked
    end
    return true
  end

  local function live(entry: Entry): boolean
    return not stopped and not entry.dead and context:owns(entry.owner)
  end
  local function current(): Entry?
    local entry = (state.current :: any) :: Entry?
    return if entry and entries[entry.handle] == entry then entry else nil
  end
  local function resume(entry: Entry): boolean
    local index = table.find(suspended, entry)
    if index then
      table.remove(suspended, index)
    end
    return index ~= nil
  end
  -- The suspended target that keeps the virtual keyboard in place.
  local function waiting(): contract.TargetHandle?
    for index = #suspended, 1, -1 do
      local entry = suspended[index]
      local target = entry.target
      if live(entry) and target and target.kind == 'local' and target.wantsKeyboard then
        return entry.handle
      end
    end
    return nil
  end
  local function change(): contract.Change
    local entry = current()
    local target = entry and entry.target
    local value: contract.Change = {
      target = if entry and live(entry) then entry.handle else nil,
      revision = state.revision,
      kind = if target then target.kind else 'none',
      wantsKeyboard = target ~= nil and target.kind == 'local' and target.wantsKeyboard,
      suspended = waiting(),
    }
    return table.freeze(value)
  end
  local function resetSources(): boolean
    withdrawing += 1
    local ok = true
    for _, made in table.clone(sources) do
      if not made.reset() then
        ok = false
      end
    end
    withdrawing -= 1
    state.failed = state.failed or not ok
    failed = state.failed
    if withdrawing == 0 and sweepAgain and not sweeping then
      sweepSafely()
    end
    return ok
  end
  -- `quiet` leaves out the callback of a receiver that is suspended, or that takes its focus back from a suspension.
  local function notify(previous: Entry?, quiet: { read blur: boolean, read focus: boolean }): ()
    local revision = state.revision
    local notification = change()
    local old = previous and previous.target
    if previous and not quiet.blur and live(previous) and old and old.kind == 'local' and old.receiver.onBlur then
      protected.call('focus: blur ' .. plugin.ownerLabel(previous.owner), function(): ()
        old.receiver.onBlur(notification)
      end)
    end
    if state.revision ~= revision then
      return
    end
    local entry = current()
    local target = entry and entry.target
    if entry and not quiet.focus and live(entry) and target and target.kind == 'local' and target.receiver.onFocus then
      protected.call('focus: focus ' .. plugin.ownerLabel(entry.owner), function(): ()
        target.receiver.onFocus(notification)
      end)
    end
    if state.revision ~= revision then
      return
    end
    heard:each('focus: listener', function(run: (contract.Change) -> ()): ()
      run(notification)
    end, function(): boolean
      return state.revision == revision
    end)
  end
  -- Ends every suspension, because the user or a program chose a target, and tells the listeners unless a change of the
  -- route is about to.
  local function forget(publish: boolean): ()
    local before = waiting()
    table.clear(suspended)
    if before and publish then
      notify(nil, { blur = true, focus = true })
    end
  end
  local function transition(entry: Entry?, operation: Operation): boolean
    local blur, follow = operation == 'blur', operation == 'follow'
    if entry and not blur and (not live(entry) or withdrawing > 0 or not eligible(entry)) then
      if not sweeping and withdrawing == 0 and not eligible(entry) then
        transition(entry, 'blur')
      end
      return false
    end
    local waited = entry ~= nil and blur and state.current ~= entry and resume(entry)
    if waited then
      notify(nil, { blur = true, focus = true })
    end
    if entry and not blur and state.current == entry then
      if not follow then
        forget(true)
      end
      -- The native seat takes the focus again, because a popup's keyboard grab ignores a change made while it lasted.
      local kept = false
      protected.call('focus: reassert ' .. plugin.ownerLabel(entry.owner), function(): ()
        kept = routes.reassert(state, entry)
      end)
      return kept
    end
    local previous, revision = current(), state.revision
    if not blur and state.failed then
      return false
    end
    if not blur or state.current == entry then
      if not resetSources() and not blur then
        return false
      end
      if state.revision ~= revision or (entry and not blur and (not live(entry) or not eligible(entry))) then
        return false
      end
    end
    local sourcesReady = not failed
    if blur then
      withdrawing += 1
    end
    local ok, accepted = pcall(function(): boolean
      local selected = entry
      if selected then
        return if blur
          then routes.blur(state, selected)
          else routes.focus(state, selected, function(): boolean
            return live(selected) and eligible(selected)
          end)
      end
      return false
    end)
    if blur then
      withdrawing -= 1
    end
    if withdrawing == 0 and sweepAgain and not sweeping then
      sweepSafely()
    end
    if state.revision ~= revision then
      local target = entry and entry.target
      if entry and not blur and target and target.kind == 'native' then
        recentSeat = target.seat or lunette.defaultSeat()
        entry.seatId = recentSeat and recentSeat.id
      end
      local resumed = entry ~= nil and resume(entry)
      local left = previous and previous.target
      local leaves = follow and previous ~= nil and previous ~= entry and left ~= nil and left.kind == 'local'
      if operation == 'focus' then
        forget(false)
      elseif leaves and previous then
        table.insert(suspended, previous)
      end
      notify(previous, { blur = leaves, focus = follow and resumed })
    end
    if not ok then
      failed = true
      protected.call(
        'focus: transition ' .. (if entry then plugin.ownerLabel(entry.owner) else 'shutdown'),
        function(): ()
          error(accepted, 0)
        end
      )
      return false
    end
    return (accepted or waited) and sourcesReady
  end

  local function register(owner: contract.Owner, target: contract.Target): contract.TargetHandle
    context:checkOwner(owner)
    local copied = validation.target(target)
    local entry: Entry
    local handle: contract.TargetHandle = setmetatable({}, {
      __index = function(_self: unknown, key: string): unknown
        if key == 'dead' then
          return not live(entry)
        elseif key == 'suspended' then
          return live(entry) and table.find(suspended, entry) ~= nil
        elseif key == 'focus' then
          return function(_self: contract.TargetHandle): boolean
            return transition(entry, 'focus')
          end
        elseif key == 'follow' then
          return function(_self: contract.TargetHandle): boolean
            return transition(entry, 'follow')
          end
        elseif key == 'blur' then
          return function(_self: contract.TargetHandle): boolean
            return if live(entry) then transition(entry, 'blur') else false
          end
        elseif key == 'destroy' then
          return function(_self: contract.TargetHandle): boolean
            if entry.dead then
              return false
            end
            local effect = entry.effect
            if effect then
              effect:dispose()
            end
            return true
          end
        end
        return nil
      end,
      __newindex = function(): ()
        error('focus: target handles are readonly', 2)
      end,
    }) :: contract.TargetHandle
    local registered: Entry =
      { target = copied, owner = owner, handle = handle, effect = nil, dead = false, seatId = nil }
    entry = registered
    entry.effect = context:acquire(owner, function(): () -> ()
      entries[handle] = entry
      return function(): ()
        if entry.dead then
          return
        end
        entry.dead = true
        entry.target = nil
        transition(entry, 'blur')
        entries[handle] = nil
      end
    end)
    return handle
  end

  local function sweep(): ()
    for _, entry in pairs(table.clone(entries)) do
      local target = entry.target
      if target and target.kind == 'native' and not eligible(entry) then
        revoked[entry] = true
      end
    end
    for entry in pairs(table.clone(revoked)) do
      transition(entry, 'blur')
      revoked[entry] = nil
    end
  end
  sweepSafely = function(): ()
    if sweeping or withdrawing > 0 then
      return
    end
    sweeping = true
    repeat
      sweepAgain = false
      sweep()
    until not sweepAgain
    sweeping = false
    if detaching then
      panelService = nil
      detaching = false
    end
  end
  local function requestSweep(): ()
    sweepAgain = true
    sweepSafely()
  end
  context:child(plugin.consumer<<{}, {}>>({
    name = 'focus/panel-locks',
    requires = { panels.capability },
    init = function(observer: plugin.Context, _settings: {}): ()
      local connected: panels.Service = observer:require(panels.capability)
      observer:effect(function(): () -> ()
        panelService = connected
        return function(): ()
          -- Keep the connection until every native authority is withdrawn, including older routes.
          detaching = true
          requestSweep()
        end
      end)
      connected:onLockChanged(observer, {
        run = function(panel: panels.Panel): ()
          -- A prior listener may already have unlocked the panel; the transition still revokes its routes.
          local sink = panel.source.sink
          for _, entry in pairs(entries) do
            local target = entry.target
            if target and target.kind == 'native' and target.sink == sink then
              revoked[entry] = true
            end
          end
          requestSweep()
        end,
      })
      connected:onAdded(observer, {
        run = function(_panel: panels.Panel): ()
          requestSweep()
        end,
      })
      requestSweep()
    end,
  }).definition)
  local lossObserver = plugin.consumer<<{}, {}>> {
    name = 'focus/native-loss',
    requires = { frame.capability },
    init = function(observer: plugin.Context, _settings: {}): ()
      local clock: frame.Service = observer:require(frame.capability)
      clock:onUpdate(observer, {
        phase = 'input',
        order = -100,
        run = function(dt: number): ()
          sweepSafely()
          for _, made in table.clone(sources) do
            local tick = made.tick
            if tick and table.find(sources, made) then
              tick(dt)
            end
          end
        end,
      })
    end,
  }
  context:child(lossObserver.definition)

  local function keymapSeat(): lunette.Seat?
    local entry = current()
    local target = entry and entry.target
    if target and target.kind == 'local' and target.keymapSeat and not target.keymapSeat.dead then
      return target.keymapSeat
    end
    if recentSeat and not recentSeat.dead then
      return recentSeat
    end
    for _, seat in ipairs(lunette.seats()) do
      if not seat.dead then
        return seat
      end
    end
    return nil
  end

  -- Makes a source for an owner and keeps it registered until either ends.
  local function acquire<S>(owner: contract.Owner, make: (routing.Routing) -> (S, Made, () -> ())): S
    context:checkOwner(owner)
    local lifetime: plugin.Effect? = nil
    local value, effect = context:resource(owner, function(): (S, () -> ())
      local public, made, inverse = make {
        snapshot = function(): routing.Snapshot
          sweepSafely()
          local entry = current()
          return {
            handle = if entry and eligible(entry) then entry.handle else nil,
            target = if entry and eligible(entry) then entry.target else nil,
            owner = if entry and eligible(entry) then entry.owner else nil,
            revision = state.revision,
          }
        end,
        dispose = function(): ()
          local owned = lifetime
          lifetime = nil
          if owned then
            owned:dispose()
          end
        end,
        blocked = function(): contract.Result?
          if withdrawing > 0 or detaching then
            local result: contract.Result = { kind = 'refused', message = 'native focus is being withdrawn' }
            return table.freeze(result)
          end
          if state.failed then
            local result: contract.Result = { kind = 'refused', message = 'native focus cleanup is unresolved' }
            return table.freeze(result)
          end
          return nil
        end,
        cleanup = function(active: boolean): ()
          withdrawing += if active then 1 else -1
          if not active and withdrawing == 0 and sweepAgain and not sweeping then
            sweepSafely()
          end
        end,
        keymapSeat = keymapSeat,
        repeating = repeating,
      }
      table.insert(sources, made)
      return public,
        function(): ()
          local index = table.find(sources, made)
          if index then
            table.remove(sources, index)
          end
          lifetime = nil
          inverse()
        end
    end)
    lifetime = effect
    return value
  end

  context:effect(function(): () -> ()
    return function(): ()
      stopped = true
      heard:clear()
      for _, made in table.clone(sources) do
        made.destroy()
      end
      for _, entry in pairs(table.clone(entries)) do
        entry.dead, entry.target = true, nil
        transition(entry, 'blur')
      end
      table.clear(entries)
    end
  end)

  return {
    register = function(_self: Service, owner: contract.Owner, target: contract.Target): contract.TargetHandle
      return register(owner, target)
    end,
    focused = function(_self: Service): contract.TargetHandle?
      sweepSafely()
      local entry = current()
      if not entry or not live(entry) or not eligible(entry) then
        return nil
      end
      if not routes.current(state) then
        transition(entry, 'blur')
        return nil
      end
      return entry.handle
    end,
    focusedSink = function(self: Service): lunette.Sink?
      local handle = self:focused()
      local entry = current()
      local target = if handle and entry and entry.handle == handle then entry.target else nil
      return if target and target.kind == 'native' then target.sink else nil
    end,
    focusedSurface = function(self: Service): vocabulary.Surface?
      local handle = self:focused()
      local entry = current()
      local target = if handle and entry and entry.handle == handle then entry.target else nil
      return if target and target.kind == 'local' then target.surface else nil
    end,
    onChanged = function(_self: Service, owner: contract.Owner, listener: contract.Listener): plugin.Effect
      context:checkOwner(owner)
      listeners.check('focus onChanged', listener)
      return heard:add(owner, listener.run)
    end,
    newSource = function(_self: Service, owner: contract.Owner): contract.Source
      return acquire(owner, function(given: routing.Routing): (contract.Source, Made, () -> ())
        local public, tick, inverse = source.new(context, owner, given)
        local made: Made = {
          owner = owner,
          reset = function(): boolean
            return public:reset()
          end,
          destroy = function(): boolean
            return public:destroy()
          end,
          tick = tick,
        }
        return public, made, inverse
      end)
    end,
    newPhysicalSource = function(
      _self: Service,
      owner: contract.Owner,
      options: contract.PhysicalOptions
    ): contract.PhysicalSource
      return acquire(owner, function(given: routing.Routing): (contract.PhysicalSource, Made, () -> ())
        local public, lead, inverse = physical.new(context, owner, options, given)
        local made: Made = {
          owner = owner,
          reset = function(): boolean
            return public:reset()
          end,
          destroy = function(): boolean
            return public:destroy()
          end,
          lead = lead,
        }
        return public, made, inverse
      end)
    end,
    leadModifiers = function(_self: Service, sink: lunette.Sink): ()
      local connected = panelService
      if stopped or sink.dead or (connected and connected:isInputLocked(sink)) then
        return
      end
      for _, made in table.clone(sources) do
        local lead = made.lead
        if lead and table.find(sources, made) then
          lead(sink)
        end
      end
    end,
    inspect = function(_self: Service): inspection.Snapshot
      local result: { inspection.Registration } = {}
      for _, entry in pairs(entries) do
        local target = entry.target
        result[#result + 1] = inspection.registration('focus', 'focus.register', entry.owner, nil, live(entry), {
          current = state.current == entry,
          suspended = table.find(suspended, entry) ~= nil,
          kind = if target then target.kind else 'none',
          wantsKeyboard = target ~= nil and target.kind == 'local' and target.wantsKeyboard,
          revision = state.revision,
          seatId = entry.seatId,
        })
      end
      local selected = current()
      local selectedTarget = selected and selected.target
      local seat = keymapSeat()
      for _, registration in ipairs(heard:inspect 'focus.onChanged') do
        result[#result + 1] = registration
      end
      local count = 0
      for _, made in sources do
        count += 1
        result[#result + 1] =
          inspection.registration('producer', 'focus.newSource', made.owner, nil, context:owns(made.owner))
      end
      return inspection.snapshot(result, {
        revision = state.revision,
        sourceCount = count,
        failed = failed or state.failed,
        kind = if selectedTarget then selectedTarget.kind else 'none',
        keymapSeatId = if seat then seat.id else nil,
      }, { 'receiver callbacks are private' })
    end,
  }
end

return plugin.provider<<Config, Settings, Service>> {
  name = 'focus',
  capability = contract.capability,
  schema = config.schema,
  build = create,
}
