-- Owns pointer lifetimes and orders input capture, native focus, and manipulation sessions.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local contracts = require '@lunette-contracts/interaction'
local dropsContract = require '@lunette-contracts/drops'
local focusContract = require '@lunette-contracts/focus'
local frameContract = require '@lunette-contracts/frame'
local bindings = require '@lunette-contracts/bindings'
local panelsContract = require '@lunette-contracts/panels'
local vocabulary = require '@lunette-contracts/vocabulary'
local picking = require '@lunette-plugins/interaction/picking'
local input = require '@self/private/input'
local cleanup = require '@lunette-plugins/lifecycle/cleanup'
local nativeFocus = require '@self/private/native-focus'
local sessions = require '@self/private/sessions'
local surfaceTarget = require '@self/private/surface-target'
local manipulationHistory = require '@self/private/manipulation-history'
local refusals = require '@self/private/refusals'
local inspection = require '@lunette-contracts/inspection'
local config = require '@self/config'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local listeners = require '@lunette-plugins/registration/listeners'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local registrations = require '@lunette-plugins/input/binding-registrations'

local CLEANUP = 'interaction: pointer cleanup'
-- The order of key routing within the binding phase: before the bindings broker, which takes the default order.
local KEY_ROUTING_ORDER = -100

type Track = { owner: plugin.Owner, run: contracts.PrimaryTrack }

type Service = contracts.Service
type Pointer = contracts.Pointer
type Surface = contracts.Surface
type State = input.State & nativeFocus.State & {
  kind: contracts.InteractorKind,
  tuning: contracts.Tuning,
  session: contracts.Session?,
  pointer: Pointer?,
  gripped: boolean,
  primaryTrack: Track?,
  suppressedHit: { surface: Surface, x: number?, y: number? }?,
  -- The input of the last update.
  aimed: contracts.Input?,
  pulse: ((contracts.Haptic) -> boolean)?,
  resting: ((boolean?) -> (Surface?, number?, number?))?,
  -- Whether the user has moved the pointer since the motion observers last heard of it.
  moved: boolean,
}

export type DriveBase = config.DriveBase
export type Drive = config.Drive
export type Settings = config.Settings
export type Config = config.Config

local READABLE: { [string]: boolean } = {
  kind = true,
  seat = true,
  tuning = true,
  hovered = true,
  hitX = true,
  hitY = true,
  distance = true,
  session = true,
  dead = true,
}
local KINDS: { [contracts.InteractorKind]: boolean } = { controller = true, hand = true, mouse = true }
local BUTTONS: { [string]: boolean } = {}
for _, button in ipairs(vocabulary.POINTER_BUTTONS) do
  BUTTONS[button] = true
end

local function build(context: plugin.Context, settings: Settings): Service
  local active = true
  local TUNING = settings.tuning
  local pointers: { Pointer } = {}
  local states: { [Pointer]: State } = {}
  local owners: { [Pointer]: contracts.Owner } = {}
  local dropService: dropsContract.Service = context:require(dropsContract.capability)
  local focusService: focusContract.Service = context:require(focusContract.capability)
  local panelService: panelsContract.Service? = nil
  local lockCleanup = 0
  local lockQueryFailed = false

  local filters = plugin.ordered<<(Surface) -> boolean>>(context)
  local function pointingSuppressed(surface: Surface): boolean
    for _, filter in filters:list() do
      if filter.active and context:owns(filter.owner) then
        local answer = false
        protected.call('interaction: pointing filter', function(): ()
          answer = filter.value(surface)
        end)
        if answer then
          return true
        end
      end
    end
    return false
  end

  local function allowed(sink: lunette.Sink?, surface: Surface?): boolean
    if lockQueryFailed or (surface and (surface.locked or pointingSuppressed(surface))) then
      return false
    end
    local panels = panelService
    if sink and panels then
      local ok, locked = pcall(function(): boolean
        return panels:isInputLocked(sink)
      end)
      if not ok then
        lockQueryFailed = true
        protected.call('interaction: panel lock eligibility', function(): ()
          error(locked, 0)
        end)
        return false
      end
      return not locked
    end
    return true
  end

  local function live(state: State): boolean
    return active
      and context:active()
      and not state.dead
      and not state.failed
      and not state.withdrawing
      and lockCleanup == 0
  end

  -- The state of each pointer bound to a session, kept after its destruction so that the session's end can unbind it.
  local bound: { [Pointer]: State } = setmetatable({}, { __mode = 'k' }) :: any
  local producer: manipulationHistory.Producer
  -- The provider holds the session context for the input methods that drive live sessions, and the key routing
  -- context for the mouse and keyboard while a session holds key routing, so the bindings of those contexts apply and
  -- shadow the less specific bindings of the same controls.
  local contexts = registrations.connect(context, 'interaction/bindings', {
    {
      name = 'cancel',
      title = 'Cancel',
      description = 'Cancels the manipulation that the mouse or the keyboard drives and returns the panel to where it '
        .. 'started.',
      context = 'key-routing',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'escape' } } } },
    },
  })
  local phases = listeners.new<<(contracts.Phase) -> ()>>(context)
  local function publish(phase: contracts.Phase): ()
    phases:each('interaction: phase observer', function(run: (contracts.Phase) -> ()): ()
      run(phase)
    end)
  end

  local manipulation = sessions.new {
    context = context,
    kindOf = function(pointer: Pointer): contracts.InteractorKind?
      local state = states[pointer]
      if not state or not live(state) or state.session ~= nil then
        return nil
      end
      return state.kind
    end,
    bind = function(pointer: Pointer, session: contracts.Session): boolean
      local state = states[pointer]
      if not state or not live(state) or state.session ~= nil then
        return false
      end
      state.session = session
      state.primaryTrack = nil
      bound[pointer] = state
      -- A session's interactor delivers no gestures, but keeps its native presses until their releases.
      cleanup.run(CLEANUP, input.detach(state, pointer, nil, 'session', false))
      return live(state) and state.session == session
    end,
    unbind = function(pointer: Pointer): ()
      local state = bound[pointer]
      bound[pointer] = nil
      if state and state.session then
        state.session = nil
        state.generation += 1
      end
    end,
    observed = function(): boolean
      return phases:any()
    end,
    hover = function(session: contracts.Session, state: contracts.TargetState): ()
      if active then
        publish(table.freeze { kind = 'hover' :: 'hover', session = session, state = state })
      end
    end,
    dropped = function(target: contracts.Target, state: contracts.TargetState): ()
      -- Pending unload forbids acquisition but still permits this terminal notification before cleanup.
      if active then
        publish(table.freeze { kind = 'drop' :: 'drop', target = target, state = state })
        local surface = target.surface
        if surface then
          dropService:emit(context, { surface = surface })
        end
      end
    end,
    committed = function(changes: { read [number]: sessions.Change }, grouped: boolean, key: string?): ()
      producer.committed(changes, grouped, key)
    end,
    driven = function(methods: { bindings.Method }, routed: boolean): ()
      contexts:hold('session', methods)
      contexts:hold('key-routing', if routed then { 'keyboardMouse' :: bindings.Method } else {})
    end,
    cancels = function(): boolean
      return contexts:applies('cancel', 'keyboardMouse')
    end,
    grace = settings.trackingGrace,
    coalescing = settings.coalescingInterval,
    deadline = settings.resizeDeadline,
  }
  -- Host input capture that ends, whatever the reason, hands the mouse and the keyboard back to the host desktop, so the
  -- sessions they drive cancel. docs/development/native/host-desktop.md#activation-and-release lists the releases.
  context:on {
    event = lunette.onInputCaptureChanged,
    run = function(event: lunette.InputCaptureChangedEvent): ()
      if active and event.change == 'ended' then
        manipulation.sourceEnded()
        for _, state in states do
          if state.kind == 'mouse' then
            state.primaryTrack = nil
          end
        end
      end
    end,
  }
  -- A target holds its surface, and a weak-keyed table marks its values strongly, so a cache weak only in its keys
  -- would keep every surface it ever saw. A target that nothing else holds is rebuilt on the next request.
  local targets: { [Surface]: contracts.Target } = setmetatable({}, { __mode = 'kv' }) :: any

  local function targetFor(surface: Surface): contracts.Target?
    if surface.dead then
      return nil
    end
    local target = targets[surface]
    if target == nil then
      target = surfaceTarget.new(surface)
      targets[surface] = target
      if target then
        producer.seen(surface)
      end
    end
    return target
  end

  producer = manipulationHistory.new {
    context = context,
    targetFor = targetFor,
    sessionOf = manipulation.sessionOf,
    begin = function(owner: contracts.Owner, target: contracts.Target): contracts.SessionControl?
      return if active then manipulation.begin(owner, { target = target }) else nil
    end,
    panels = function(): panelsContract.Service?
      return panelService
    end,
    settle = function(): ()
      if active then
        manipulation.settleCoalescing()
      end
    end,
    waiting = function(target: contracts.Target?): boolean
      return active and manipulation.waiting(target)
    end,
    settled = function(target: contracts.Target, run: (contracts.TargetState) -> ()): ()
      if active then
        manipulation.settled(target, run)
      end
    end,
  }
  context:child(producer.definition)
  local refused = refusals.new(context, manipulation.sessionOf)
  local edges = plugin.ordered<<contracts.EdgeObserver>>(context)
  local motions = listeners.new<<(Pointer, contracts.Under?) -> ()>>(context)

  -- What lies under a pointer, from the surface that it hovers, or rests on without hovering.
  local function underneath(state: State, fresh: boolean?): contracts.Under?
    local surface: Surface?, x: number?, y: number? = state.hovered, state.hitX, state.hitY
    local resting = state.resting
    local hit = state.suppressedHit
    if hit and pointingSuppressed(hit.surface) then
      surface, x, y = hit.surface, hit.x, hit.y
    end
    if resting and (fresh or surface == nil) then
      surface, x, y = nil, nil, nil
      protected.call('interaction: resting pointer', function(): ()
        surface, x, y = resting(fresh)
      end)
    end
    if surface == nil or surface.dead or surface.hidden then
      return nil
    end
    local found: Surface = surface
    local panel, frame = found, false
    local class: 'content' | 'titlebar' | 'frame-edge' | 'handle' = 'content'
    protected.call('interaction: surface under a pointer', function(): ()
      local redirect = found.grabTarget
      panel = if redirect then redirect(found) or found else found
      local frameAt = found.frameAt
      frame = frameAt ~= nil and x ~= nil and y ~= nil and frameAt(found, x, y) == true
      if frame and x and y then
        local framePartAt = found.framePartAt
        class = if framePartAt then framePartAt(found, x, y) else 'titlebar'
      end
    end)
    local under: contracts.Under =
      { surface = found, panel = panel, part = if frame then 'frame' else 'content', class = class }
    return table.freeze(under)
  end

  local function reportMotion(state: State, pointer: Pointer): ()
    if not state.moved or state.session or next(state.held) ~= nil or not motions:any() then
      return
    end
    state.moved = false
    local found = underneath(state)
    motions:each('interaction: motion observer', function(run: (Pointer, contracts.Under?) -> ()): ()
      run(pointer, found)
    end)
  end

  -- Press observers, oldest first; each ends with its owner.
  local observers: { contracts.PressObserver } = {}

  -- Live `holdHostCursor` effects.
  local cursorHolds = 0

  local function newHost(state: State): input.Host
    return {
      live = function(): boolean
        return live(state)
      end,
      allowed = allowed,
      focus = function(sink: lunette.Sink?)
        if settings.focusOnPress and allowed(sink, nil) then
          local generation = state.generation
          nativeFocus.give(state, sink, 'press', context, focusService, function(): boolean
            return live(state) and state.generation == generation
          end)
        end
      end,
      lead = function(sink: lunette.Sink): ()
        if state.kind == 'mouse' then
          focusService:leadModifiers(sink)
        end
      end,
      focusesFirst = state.kind == 'mouse',
      hostCursorHeld = function(): boolean
        return cursorHolds > 0
      end,
      pressed = function(target: Surface?): ()
        for _, observer in table.clone(observers) do
          -- An observer that an earlier one removed does not run.
          if table.find(observers, observer) then
            protected.call('interaction: press observer', function(): ()
              observer.run(target)
            end)
          end
        end
      end,
      hoveredByAnother = function(target: Surface): boolean
        for _, other in pairs(states) do
          if other ~= state and not other.dead and other.hovered == target then
            return true
          end
        end
        return false
      end,
    }
  end

  local function host(state: State): input.Host
    local made = state.host or newHost(state)
    state.host = made
    return made
  end

  -- `interactorLost` says whether the pointer stops driving its session, as on tracking loss or destruction. A pointer
  -- withdrawn from content because the panels provider was replaced keeps its session, which the removal of its
  -- target ends.
  local function withdraw(
    state: State,
    pointer: Pointer,
    reason: contracts.CancelReason,
    revokeFocus: boolean,
    interactorLost: boolean
  ): ()
    state.withdrawing = true
    state.primaryTrack, state.suppressedHit = nil, nil
    if reason == 'tracking-loss' then
      state.quarantined = true
    end
    local inverses = input.detach(state, pointer, nil, reason)
    local session = state.session
    if session and interactorLost then
      -- A destroyed pointer cannot return within the grace period.
      local immediate = state.dead
      inverses[#inverses + 1] = function(): ()
        manipulation.lose(session, pointer, immediate)
      end
    end
    for _, inverse in ipairs(input.clearHover(state, pointer, host(state))) do
      inverses[#inverses + 1] = inverse
    end
    if revokeFocus then
      local focused = nativeFocus.detach(state)
      if focused then
        inverses[#inverses + 1] = focused
      end
    end
    state.gripped = false
    local ok, failure = pcall(cleanup.run, CLEANUP, inverses)
    state.withdrawing = false
    if not ok then
      error(failure, 0)
    end
  end

  local function defaultDrive(pointer: Pointer, frame: contracts.Input, offered: { read [number]: Surface }): ()
    local state = states[pointer]
    if not state then
      if pointer.dead then
        return
      end
      error('interaction: drive was given a pointer this activation did not make', 2)
    end
    if not live(state) then
      return
    end
    local beforeValidation = state.generation
    input.validate(frame)
    if not live(state) or state.generation ~= beforeValidation then
      return
    end
    cleanup.run(CLEANUP, input.revoke(state, pointer, host(state)))
    state.generation += 1
    local generation = state.generation
    local function current(): boolean
      return live(state) and state.generation == generation
    end
    local sample = input.sample(state, frame.buttons or {})
    input.resolve(state, pointer, offered)
    if not current() then
      return
    end
    local gripped = frame.grip
    local session = state.session
    if session then
      state.gripped = gripped
      local target = session.target
      -- A transform lock that engages mid-session commits it, and the held input cannot then press the content.
      if target.transformLocked and not target.dead then
        for button in sample.held do
          state.blocked[button] = true
        end
      end
      manipulation.drive(session, pointer, frame, offered)
      if live(state) then
        cleanup.run(CLEANUP, input.releases(state, pointer, sample))
      end
      return
    end
    local tracked = state.primaryTrack
    state.primaryTrack = nil
    local gripDown = gripped and not state.gripped
    state.gripped = gripped
    -- The grip can take over a controller press that has not yet selected a panel.
    if tracked and not gripDown then
      local keep = false
      if context:owns(tracked.owner) then
        protected.call('interaction: tracked primary', function(): ()
          keep = tracked.run(frame)
        end)
      end
      if keep and sample.held.left and current() and not state.session then
        state.primaryTrack = tracked
      end
      cleanup.run(CLEANUP, input.releases(state, pointer, sample))
      return
    end
    local hit, x, y, distance = picking.pick(offered, frame.origin, frame.direction, state.tuning.reach)
    if not current() then
      return
    end
    input.coordinates(x, y, distance)
    local sink = hit and hit.sink and hit:sink() or nil
    if not current() then
      return
    end
    local suppressed = hit ~= nil and pointingSuppressed(hit)
    state.suppressedHit = if suppressed and hit then { surface = hit, x = x, y = y } else nil
    if suppressed then
      input.hover(state, pointer, nil, nil, nil, nil, nil, host(state))
    else
      input.hover(state, pointer, hit, x, y, distance, sink, host(state))
    end
    if not current() then
      return
    end
    -- The rest of a gesture whose press a mechanism took is that mechanism's, whether or not a session came of it.
    if input.taken(state) and not gripDown then
      cleanup.run(CLEANUP, input.releases(state, pointer, sample))
      return
    end
    local primaryDown = sample.down.left == true
    local secondaryDown = sample.down.right == true
    local deadZone = state.tuning.scrollDeadZone
    local scrolled = math.abs(frame.scrollX or 0) > deadZone or math.abs(frame.scrollY or 0) > deadZone
    local consumed = false
    local unclaimed: (() -> ())? = nil
    local pressed = gripDown or primaryDown or secondaryDown or scrolled
    if pressed then
      local observerOwner: plugin.Owner? = nil
      local function consume(): ()
        consumed = true
      end
      local function trackPrimary(run: contracts.PrimaryTrack): ()
        local owner = observerOwner
        if not primaryDown or not owner or not current() then
          error('interaction: only a live primary edge can be tracked', 2)
        end
        assert(type(run) == 'function', 'interaction: trackPrimary takes a function')
        state.primaryTrack = { owner = owner, run = run }
        consume()
      end
      local miss: contracts.Miss = table.freeze {
        grip = gripDown,
        primary = primaryDown,
        secondary = secondaryDown,
        scroll = scrolled,
        consume = consume,
        trackPrimary = trackPrimary,
      }
      local edge: contracts.Edge? = if hit
        then table.freeze {
          surface = hit,
          x = x,
          y = y,
          distance = distance,
          grip = gripDown,
          primary = primaryDown,
          secondary = secondaryDown,
          scroll = scrolled,
          offered = function(candidate: Surface): boolean
            return table.find(offered :: any, candidate) ~= nil
          end,
          consume = consume,
          trackPrimary = trackPrimary,
          claim = function(run: () -> ()): ()
            unclaimed = unclaimed or run
          end,
        }
        else nil
      for _, entry in edges:list() do
        if state.session or consumed or not live(state) or (edge and not current()) then
          break
        end
        if entry.active and context:owns(entry.owner) then
          observerOwner = entry.owner
          local observer = entry.value
          protected.call('interaction: edge observer', function(): ()
            if edge then
              observer.run(pointer, frame, edge)
            elseif observer.miss then
              observer.miss(pointer, frame, miss)
            end
          end)
          observerOwner = nil
        end
      end
      local report = unclaimed
      if report and not state.session and not consumed then
        consumed = true
        protected.call('interaction: claimed edge', report)
      end
      if state.session or consumed or suppressed then
        input.take(state, sample)
      end
      if state.session or input.taken(state) or suppressed then
        cleanup.run(CLEANUP, input.releases(state, pointer, sample))
        return
      end
      if not current() or (hit and hit.dead) then
        return
      end
    end
    if suppressed then
      cleanup.run(CLEANUP, input.releases(state, pointer, sample))
      return
    end
    input.motion(state, pointer, frame, hit, sink, state.tuning.reach, host(state))
    if not current() then
      return
    end
    local dx, dy = picking.scrollDelta {
      x = if consumed then 0 else frame.scrollX or 0,
      y = if consumed then 0 else frame.scrollY or 0,
      dt = frame.dt,
      tuning = state.tuning,
      scale = if hit and hit.kind == nil then state.tuning.toolkitScrollScale else nil,
    }
    input.scroll(state, pointer, hit, sink, dx, dy, host(state))
    if current() then
      input.buttons(state, pointer, sample, sink, hit, host(state))
    end
  end

  context:child(plugin.consumer<<{}, {}>>({
    name = 'interaction/panel-locks',
    requires = { panelsContract.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      panelService = child:require(panelsContract.capability)
      local function revoke(changed: panelsContract.Panel?): ()
        local inverses: { () -> () } = {}
        for pointer, state in pairs(states) do
          if changed then
            state.generation += 1
          end
          for _, inverse in ipairs(input.revoke(state, pointer, host(state), changed, changed and changed.source.sink)) do
            inverses[#inverses + 1] = inverse
          end
        end
        lockCleanup += 1
        local ok, failure = pcall(cleanup.run, CLEANUP, inverses)
        lockCleanup -= 1
        if not ok then
          error(failure, 0)
        end
      end
      child:effect(function(): () -> ()
        revoke()
        return function(): ()
          local inverses: { () -> () } = {}
          for pointer, state in pairs(states) do
            inverses[#inverses + 1] = function(): ()
              withdraw(state, pointer, 'provider-replaced', true, false)
            end
          end
          cleanup.run(CLEANUP, inverses)
          panelService = nil
        end
      end)
      local panels = panelService
      if panels then
        panels:onLockChanged(child, {
          run = function(changed: panelsContract.Panel): ()
            revoke(changed)
          end,
        })
        panels:onAdded(child, {
          run = function(_panel: panelsContract.Panel): ()
            revoke()
          end,
        })
        -- A closed or hidden panel cancels its session at once, and a transform lock commits it where the user stopped
        -- it.
        panels:onRemoved(child, {
          run = function(removed: panelsContract.Panel): ()
            manipulation.surfaceRemoved(removed :: any)
            producer.removed(removed :: any)
          end,
        })
        panels:onTransformLockChanged(child, {
          run = function(changed: panelsContract.Panel): ()
            manipulation.surfaceChanged(changed :: any)
          end,
        })
        panels:onHiddenChanged(child, {
          run = function(changed: panelsContract.Panel): ()
            manipulation.surfaceChanged(changed :: any)
          end,
        })
      end
    end,
  }).definition)

  -- A state proposed in the old frame, or against the old runtime origin, means nothing after a change, so every
  -- session reverts. A provider that starts with the frame already held changes nothing.
  local workspace = workspaceFrame.follow(
    context,
    'interaction/workspace-frame',
    function(_kind: workspaceFrame.Kind): ()
      manipulation.cancelAll 'frame'
    end
  )
  -- The frame provider drives the session clock and key routing. It reports origin changes made outside lunette as
  -- changes, and leaves out the reports of its own runtime recenters; while none runs, every origin change the runtime
  -- reports cancels the sessions here.
  context:child(plugin.consumer<<{}, {}>>({
    name = 'interaction/frame',
    requires = { frameContract.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local frames: frameContract.Service = child:require(frameContract.capability)
      frames:onRecenter(child, {
        run = function(): ()
          if active and not workspace:connected() then
            manipulation.cancelAll 'frame'
          end
        end,
      })
      -- Before pointing, so a lost interactor's grace runs out before its pointer would drive the session again.
      frames:onUpdate(child, {
        phase = 'input',
        run = function(dt: number): ()
          if active then
            manipulation.tick(dt)
            refused:tick(dt)
          end
        end,
      })
      -- Key routing precedes the bindings broker in the binding phase.
      frames:onKey(child, {
        phase = 'binding',
        order = KEY_ROUTING_ORDER,
        run = function(event: frameContract.HostKeyEvent): boolean?
          return active and manipulation.key(event)
        end,
      })
      frames:onText(child, {
        phase = 'binding',
        order = KEY_ROUTING_ORDER,
        run = function(event: frameContract.HostTextEvent): boolean?
          return active and manipulation.text(event)
        end,
      })
    end,
  }).definition)

  local function tuningFor(overrides: contracts.TuningOverride?): contracts.Tuning
    if not overrides then
      return TUNING
    end
    local tuning: { [string]: number } = {}
    for key, value in TUNING :: any do
      tuning[key] = (overrides :: any)[key] or value
    end
    tuning.toolkitScrollScale = overrides.toolkitScrollScale or overrides.scrollScale or TUNING.toolkitScrollScale
    return (tuning :: any) :: contracts.Tuning
  end

  local function newPointer(owner: contracts.Owner, options: contracts.PointerOptions?): Pointer
    context:checkOwner(owner)
    local pulse = options and options.vibrate
    if pulse ~= nil and type(pulse) ~= 'function' then
      error("interaction: a pointer's vibrate is a function, not a " .. type(pulse), 3)
    end
    local resting = options and options.resting
    if resting ~= nil and type(resting) ~= 'function' then
      error("interaction: a pointer's resting is a function, not a " .. type(resting), 3)
    end
    local kind = options and options.kind or 'controller'
    if not KINDS[kind] then
      error("interaction: a pointer's kind is controller, hand, or mouse, not " .. tostring(kind), 3)
    end
    local state = {
      kind = kind,
      tuning = tuningFor(options and options.tuning),
      session = nil,
      pointer = nil,
      dead = false,
      failed = false,
      generation = 0,
      withdrawing = false,
      seat = options and options.seat,
      focusTarget = nil,
      focused = nil,
      pulse = pulse,
      resting = resting,
      moved = false,
      hovered = nil,
      hoveredSink = nil,
      hitX = nil,
      hitY = nil,
      distance = nil,
      gripped = false,
      held = {},
      pressed = {},
      blocked = {},
      taken = {},
      quarantined = false,
      captures = {},
      pendingCaptures = {},
      pressedSink = {},
      host = nil,
    } :: State
    local cleanupEffect: plugin.Effect? = nil
    local public: Pointer
    local function destroyRaw(reason: contracts.CancelReason): boolean
      if state.dead then
        return false
      end
      state.dead = true
      local index = table.find(pointers, public)
      if index then
        table.remove(pointers, index)
      end
      states[public], owners[public] = nil, nil
      withdraw(state, public, reason, true, true)
      return true
    end
    local function destroy(reason: contracts.CancelReason): boolean
      if state.dead then
        return false
      end
      local effect = cleanupEffect
      cleanupEffect = nil
      cleanup.run(CLEANUP, {
        function()
          destroyRaw(reason)
        end,
        function()
          if effect then
            effect:dispose()
          end
        end,
      })
      return true
    end
    local function give(sink: lunette.Sink?, manner: nativeFocus.Manner): ()
      if live(state) and allowed(sink, nil) then
        state.generation += 1
        local generation = state.generation
        nativeFocus.give(state, sink, manner, context, focusService, function(): boolean
          return live(state) and state.generation == generation
        end)
      end
    end
    local methods = {
      hover = function(self: Pointer, target: Surface?)
        if live(state) then
          state.generation += 1
          local generation = state.generation
          local sink = target and target.sink and target:sink() or nil
          if live(state) and state.generation == generation then
            input.hover(state, self, target, nil, nil, nil, sink, host(state))
          end
        end
      end,
      focus = function(_self: Pointer, sink: lunette.Sink?)
        give(sink, 'press')
      end,
      followFocus = function(_self: Pointer, sink: lunette.Sink): boolean
        give(sink, 'follow')
        return focusService:focusedSink() == sink
      end,
      setButton = function(self: Pointer, given: contracts.ButtonState)
        local button = given.button or 'left'
        if not BUTTONS[button] then
          error('interaction: setButton presses a pointer button, not ' .. tostring(button), 2)
        end
        if live(state) then
          state.generation += 1
          input.setButton(state, self, given, host(state))
        end
      end,
      cancel = function(self: Pointer, target: Surface, reason: contracts.CancelReason)
        input.cancelReason(reason)
        if live(state) then
          cleanup.run(CLEANUP, input.detach(state, self, target, reason))
        end
      end,
      transfer = function(_self: Pointer, from: Surface, to: Surface): boolean
        return live(state) and allowed(nil, to) and input.transfer(state, from, to)
      end,
      withdraw = function(self: Pointer)
        if live(state) then
          withdraw(state, self, 'tracking-loss', false, true)
        end
      end,
      destroy = function(_self: Pointer): boolean
        return destroy(if active then 'pointer-destroyed' else 'provider-replaced')
      end,
      vibrate = function(_self: Pointer, haptic: contracts.Haptic): boolean
        local send = state.pulse
        return live(state) and send ~= nil and send(haptic) == true
      end,
      update = function(self: Pointer, frame: contracts.Input, surfaces: { read [number]: Surface })
        if live(state) then
          state.generation += 1
          input.observe(state, frame.buttons)
          state.moved = state.moved or frame.moved == true
          state.aimed = frame
          local driving = state.session ~= nil
          settings.drive(self, frame, surfaces, defaultDrive)
          -- An update that a session took picked nothing, so what the pointer hovers is older than the motion.
          if live(state) and not driving then
            reportMotion(state, self)
          end
        end
      end,
    }
    local view = setmetatable({}, {
      __index = function(_view: unknown, key: unknown): unknown
        if type(key) == 'string' and READABLE[key] then
          return (state :: any)[key]
        end
        return (methods :: any)[key]
      end,
      __newindex = function(_view: unknown, key: unknown): ()
        error('interaction: a pointer is read-only, so ' .. tostring(key) .. ' cannot be assigned', 2)
      end,
    })
    public = (view :: any) :: Pointer
    state.pointer = public
    local acquired = context:acquire(owner, function(): () -> ()
      pointers[#pointers + 1] = public
      states[public], owners[public] = state, owner
      return function()
        cleanupEffect = nil
        destroyRaw(if active then 'pointer-destroyed' else 'provider-replaced')
      end
    end)
    if not state.dead then
      cleanupEffect = acquired
    end
    return public
  end

  context:effect(function(): () -> ()
    return function()
      -- A resize that waits for its client is published while the provider can still emit its drop.
      manipulation.flush()
      active = false
      local inverses: { () -> () } = {
        -- Mechanisms that require this provider stop before it, so a session left here belongs to an owner that is
        -- stopping with it.
        function(): ()
          manipulation.cancelAll 'owner'
        end,
      }
      for _, pointer in ipairs(table.clone(pointers)) do
        inverses[#inverses + 1] = function()
          pointer:destroy()
        end
      end
      cleanup.run(CLEANUP, inverses)
    end
  end)

  -- Near reports per hand, by owner, so an owner that ends withdraws its reports.
  local near: { [contracts.Hand]: { [contracts.Owner]: boolean } } = { left = {}, right = {} }
  local reporting: { [contracts.Owner]: boolean } = {}

  return {
    reportNear = function(_self: Service, owner: contracts.Owner, hand: contracts.Hand, value: boolean): ()
      context:checkOwner(owner)
      assert(hand == 'left' or hand == 'right', `interaction: '{tostring(hand)}' is not a hand`)
      if not reporting[owner] then
        reporting[owner] = true
        context:acquire(owner, function(): () -> ()
          return function(): ()
            reporting[owner] = nil
            near.left[owner], near.right[owner] = nil, nil
          end
        end)
      end
      near[hand][owner] = if value then true else nil
    end,
    onPress = function(_self: Service, owner: contracts.Owner, observer: contracts.PressObserver): plugin.Effect
      context:checkOwner(owner)
      assert(type(observer) == 'table' and type(observer.run) == 'function', 'interaction: an observer has run')
      return context:acquire(owner, function(): () -> ()
        table.insert(observers, observer)
        return function(): ()
          local index = table.find(observers, observer)
          if index then
            table.remove(observers, index)
          end
        end
      end)
    end,
    isNear = function(_self: Service, hand: contracts.Hand): boolean
      local reports = near[hand]
      return reports ~= nil and next(reports) ~= nil
    end,
    holdHostCursor = function(_self: Service, owner: contracts.Owner): plugin.Effect
      context:checkOwner(owner)
      return context:acquire(owner, function(): () -> ()
        cursorHolds += 1
        return function(): ()
          cursorHolds -= 1
        end
      end)
    end,
    hovered = function(_self: Service, surface: Surface): boolean
      for _, state in pairs(states) do
        if not state.dead and state.hovered == surface then
          return true
        end
      end
      return false
    end,
    under = function(_self: Service, kind: contracts.InteractorKind, fresh: boolean?): contracts.Under?
      if not KINDS[kind] then
        error('interaction: under takes a controller, hand, or mouse kind, not ' .. tostring(kind), 2)
      end
      for _, pointer in ipairs(pointers) do
        local state = states[pointer]
        if state and not state.dead and state.kind == kind then
          local found = underneath(state, fresh)
          if found then
            return found
          end
        end
      end
      return nil
    end,
    pointerOf = function(_self: Service, kind: contracts.InteractorKind): Pointer?
      if not KINDS[kind] then
        error('interaction: pointerOf takes a controller, hand, or mouse kind, not ' .. tostring(kind), 2)
      end
      for _, pointer in ipairs(pointers) do
        local state = states[pointer]
        if state and state.kind == kind and live(state) then
          return pointer
        end
      end
      return nil
    end,
    aimOf = function(self: Service, kind: contracts.InteractorKind): contracts.Aim?
      local pointer = self:pointerOf(kind)
      local state = if pointer then states[pointer] else nil
      local aimed = if state then state.aimed else nil
      return if aimed
        then table.freeze { origin = aimed.origin, direction = aimed.direction, depth = aimed.depth }
        else nil
    end,
    inspect = function(_self: Service): inspection.Snapshot
      local result: { inspection.Registration } = {}
      for _, pointer in ipairs(pointers) do
        local state, owner = states[pointer], owners[pointer]
        local pressedButtons = 0
        for _, pressed in pairs(state.pressed) do
          if pressed then
            pressedButtons += 1
          end
        end
        local details: { [string]: string | number | boolean } = {
          kind = state.kind,
          hovered = state.hovered ~= nil,
          session = state.session ~= nil,
          gripped = state.gripped,
          pressedButtons = pressedButtons,
        }
        if state.seat then
          details.seatId = state.seat.id
        end
        result[#result + 1] = inspection.registration(
          'pointer',
          'interaction.newPointer',
          owner,
          nil,
          active and context:owns(owner) and not state.dead,
          details
        )
      end
      for _, registration in manipulation.inspect() do
        result[#result + 1] = registration
      end
      for _, registration in phases:inspect 'interaction.onPhase' do
        result[#result + 1] = registration
      end
      for _, registration in motions:inspect 'interaction.onMotion' do
        result[#result + 1] = registration
      end
      for position, entry in edges:list() do
        result[#result + 1] = inspection.registration(
          'listener',
          'interaction.onEdge',
          entry.owner,
          nil,
          active and entry.active and context:owns(entry.owner),
          { position = position }
        )
      end
      return inspection.snapshot(
        result,
        { active = active, leftNear = next(near.left) ~= nil, rightNear = next(near.right) ~= nil },
        { 'hovered surfaces and session targets are not retained as inspection ids' }
      )
    end,
    newPointer = function(_self: Service, owner: contracts.Owner, options: contracts.PointerOptions?): Pointer
      return newPointer(owner, options)
    end,
    onPhase = function(_self: Service, owner: contracts.Owner, observer: contracts.PhaseObserver): plugin.Effect
      context:checkOwner(owner)
      listeners.check('interaction onPhase', observer)
      return phases:add(owner, observer.run)
    end,
    onMotion = function(_self: Service, owner: contracts.Owner, observer: contracts.MotionObserver): plugin.Effect
      context:checkOwner(owner)
      listeners.check('interaction onMotion', observer)
      return motions:add(owner, observer.run)
    end,
    onEdge = function(_self: Service, owner: contracts.Owner, observer: contracts.EdgeObserver): plugin.Effect
      context:checkOwner(owner)
      if type(observer) ~= 'table' then
        error('interaction: onEdge takes an observer table, not a ' .. type(observer), 2)
      end
      plugin.rejectUnknownFields('interaction: onEdge', observer, { 'run', 'miss' }, 2)
      if type(observer.run) ~= 'function' then
        error('interaction: an edge observer has a run function, not a ' .. type(observer.run), 2)
      end
      if observer.miss ~= nil and type(observer.miss) ~= 'function' then
        error('interaction: miss is a function, not a ' .. type(observer.miss), 2)
      end
      return edges:add(owner, observer)
    end,
    targetFor = function(_self: Service, surface: Surface): contracts.Target?
      if type(surface) ~= 'table' then
        error('interaction: targetFor takes a surface, not a ' .. type(surface), 2)
      end
      return targetFor(surface)
    end,
    suppressPointing = function(_self: Service, owner: plugin.Owner, predicate: (Surface) -> boolean): plugin.Effect
      context:checkOwner(owner)
      assert(type(predicate) == 'function', 'interaction: suppressPointing takes a predicate')
      return filters:add(owner, predicate)
    end,
    pointingSuppressed = function(_self: Service, surface: Surface): boolean
      return pointingSuppressed(surface)
    end,
    groupTarget = function(
      _self: Service,
      members: { read [number]: contracts.Target },
      pivot: vector?
    ): contracts.Target?
      return if active then manipulation.groupTarget(members, pivot) else nil
    end,
    sessionOf = function(_self: Service, target: contracts.Target): contracts.Session?
      return manipulation.sessionOf(target)
    end,
    begin = function(
      _self: Service,
      owner: contracts.Owner,
      request: contracts.SessionRequest
    ): contracts.SessionControl?
      if not active then
        return nil
      end
      return manipulation.begin(owner, request)
    end,
    refused = function(_self: Service, owner: contracts.Owner, refusal: contracts.Refusal): ()
      context:checkOwner(owner)
      if active then
        refused:report(refusal)
      end
    end,
    addStage = function(_self: Service, owner: contracts.Owner, stage: contracts.Stage): plugin.Effect
      return manipulation.addStage(owner, stage)
    end,
  }
end

return plugin.provider<<Config, Settings, Service>> {
  name = 'interaction',
  capability = contracts.capability,
  requires = { dropsContract.capability, focusContract.capability },
  schema = config.schema,
  build = build,
}
