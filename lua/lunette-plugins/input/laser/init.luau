-- Each activation owns its hand registry. Owner effects release pointers and owned seats.
-- See lua/lunette-plugins/laser/README.md for the options and hooks.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local contracts = require '@lunette-contracts/laser'
local interaction = require '@lunette-contracts/interaction'
local input = require '@self/private/input'
local draw = require '@self/private/draw'
local pipeline = require '@self/private/pipeline'
local triggerLock = require '@self/private/trigger-lock'
local passState = require '@lunette-plugins/graphics/pass-state'
local inspection = require '@lunette-contracts/inspection'
local theme = require '@lunette-contracts/theme'
local style = require '@self/private/style'
local dragIcon = require '@self/private/drag-icon'
local visibility = require '@self/private/visibility'
local clientPixels = require '@lunette-plugins/graphics/client-pixels'
local bindings = require '@lunette-contracts/bindings'
local registrations = require '@lunette-plugins/input/binding-registrations'

export type Service = contracts.Service
export type Owner = contracts.Owner
export type Options = contracts.Options
export type Laser = contracts.Laser
export type Hand = contracts.Hand
export type Surface = contracts.Surface
export type Input = contracts.Input

local config = require '@self/config'

export type ReadBase = config.ReadBase
export type ReadInput = config.ReadInput
export type DrawBase = config.DrawBase
export type Draw = config.Draw
export type Mapping = input.Mapping
export type Settings = config.Settings
export type Config = config.Config
export type Beam = config.Beam
export type Stages = config.Stages
export type StagesBase = config.StagesBase
export type StagesHook = config.StagesHook

local HANDS: { Hand } = { 'left', 'right' }

-- The press, scroll, and precision bindings. The press binding's controls follow the button mappings: every mapped
-- button presses its pointer button, and a face button must have a role so that a binding can name it.
local function bindingSpecs(settings: Settings): { bindings.Spec }
  local controls: { bindings.ControllerControl } = {}
  for index, mapping in settings.buttons do
    local control = input.bindingControl(mapping.control, settings.faceButtons)
    if not control then
      error(`laser: buttons[{index}] maps the face button {mapping.control}, which faceButtons gives no role`, 0)
    end
    if not table.find(controls, control) then
      controls[#controls + 1] = control
    end
  end
  local specs: { bindings.Spec } = {}
  if #controls > 0 then
    local press: bindings.Spec = {
      name = 'press',
      description = 'Presses the primary button on the content under the ray, and drags while held.',
      context = 'always',
      controllers = {
        inputs = {
          { kind = 'controller', controls = controls, gestures = { 'tap', 'drag' }, surfaces = { 'content' } },
        },
      },
    }
    table.insert(specs, press)
  end
  local scroll: bindings.Spec = {
    name = 'scroll',
    description = 'Scrolls the content under the ray.',
    context = 'always',
    controllers = {
      label = 'Thumbstick on content',
      inputs = {
        {
          kind = 'controller',
          controls = { 'thumbstick-up', 'thumbstick-down', 'thumbstick-left', 'thumbstick-right' },
          gestures = { 'hold' },
          surfaces = { 'content' },
        },
      },
    },
  }
  table.insert(specs, scroll)
  local precision: bindings.Spec = {
    name = 'precision',
    description = 'Reduces the gain of the ray, and of a grab, while held.',
    context = 'always',
    controllers = {
      label = "Hold either hand's lower face button",
      inputs = { { kind = 'controller', controls = { 'lower-face' }, gestures = { 'hold' } } },
    },
  }
  table.insert(specs, precision)
  return specs
end

type MutableLaser = {
  owner: Owner,
  hand: Hand,
  device: input.Device,
  controller: input.Device,
  seat: lunette.Seat,
  ownsSeat: boolean,
  readInput: (Hand) -> Input?,
  pointer: interaction.Pointer,
  style: style.Style,
  read styleOverrides: contracts.StyleOverride,
  input: Input?,
  visibility: number,
  icon: dragIcon.State,
  iconShaders: clientPixels.Shaders,
  dead: boolean,
  update: (Beam, { read [number]: Surface }) -> (),
  draw: (Beam, Pass) -> (),
  vibrate: (Beam) -> boolean,
  destroy: (Beam) -> boolean,
}

type ProviderState = {
  active: boolean,
  read context: plugin.Context,
  lasers: { MutableLaser },
  read iconShaders: clientPixels.Shaders,
  read themes: theme.Service,
  read refreshStyle: () -> (),
  -- Whether the precision modifier is held, which slows every laser's pipeline.
  read precise: () -> boolean,
}

-- Pointer release errors are raised after the owned seat is released.
local function destroy(state: ProviderState, target: MutableLaser): ()
  if target.dead then
    return
  end
  target.dead = true
  dragIcon.release(target.icon)
  local index = table.find(state.lasers, target)
  if index then
    table.remove(state.lasers, index)
  end
  local released, failure = pcall(function(): ()
    target.pointer:destroy()
  end)
  if target.ownsSeat and not target.seat.dead then
    target.seat:destroy()
  end
  if not released then
    error(failure, 0)
  end
end

local function live(state: ProviderState): { MutableLaser }
  local found: { MutableLaser } = {}
  for _, target in ipairs(state.lasers) do
    if not target.dead then
      found[#found + 1] = target
    end
  end
  return found
end

-- Whether another application's scene shows beneath the session.
local function overlaid(): boolean
  local headset = lovr.headset
  return headset ~= nil and headset.isMainSessionVisible ~= nil and headset.isMainSessionVisible()
end

-- Whether any button of the frame is down, so a ray mid-gesture does not stand down.
local function held(frame: Input): boolean
  for _, down in frame.buttons do
    if down then
      return true
    end
  end
  return false
end

local function makeLaser(
  state: ProviderState,
  settings: Settings,
  owner: Owner,
  hand: Hand,
  options: Options?
): MutableLaser
  local given: Options = options or {}
  local styleOverrides = style.overrides.parse(given.style or {}, 'laser style')
  state.refreshStyle()
  local lockSettings = triggerLock.resolve(given.triggerLock, settings.triggerLock)
  -- The hook runs, and its stages are checked, before anything is acquired, so a failure leaves nothing to release.
  local gains = pipeline.new(settings.stages(hand, config.baseStages(settings)))
  local device = input.devices[hand]
  if not device then
    error("laser: '" .. tostring(hand) .. "' is not a hand a laser is made for", 2)
  end

  local interactionService: interaction.Service = state.context:require(interaction.capability)
  local cleanupEffect: plugin.Effect? = nil
  local created, acquired = state.context:resource(owner, function(): (MutableLaser, () -> ())
    local seat = given.seat or lunette.newSeat { name = given.name or ('laser.' .. hand) }
    local controller = input.controllers[hand]
    -- Haptics use the controller that supplies this hand's input.
    local function pulse(haptic: interaction.Haptic): boolean
      local headset = lovr.headset
      if not state.active or not headset or not headset.vibrate then
        return false
      end
      return headset.vibrate(controller, haptic.strength, haptic.duration, 0) and true
    end
    local made, pointer = pcall(function(): interaction.Pointer
      return interactionService:newPointer(
        state.context,
        { kind = input.kind(device), seat = seat, tuning = given.tuning, vibrate = pulse }
      )
    end)
    if not made then
      if not given.seat and not seat.dead then
        seat:destroy()
      end
      error(pointer, 0)
    end
    local frameInput: Input? = nil
    -- Whether the pointer drove a session at the last update, so the update after the session ends discards the
    -- offset that the session accumulated.
    local drove = false
    local previousRaw: triggerLock.RawAim? = nil
    local lockState: triggerLock.State = triggerLock.ready()
    local withdrawn = false
    local gripBlocked = false
    -- Near beats far: while this hand's fingertip is reported near a surface, an idle ray stands down and hides. A ray
    -- that holds a button or a grab keeps going until it is idle.
    local standing = false
    local wasHeld = false
    local target: MutableLaser
    target = {
      owner = owner,
      hand = hand,
      device = device,
      controller = controller,
      seat = seat,
      ownsSeat = given.seat == nil,
      readInput = given.readInput or function(which: Hand): Input?
        return settings.readInput(which, function(asked: Hand): Input?
          local headset = lovr.headset
          if not headset then
            return nil
          end
          return input.fromHeadset(asked, headset, settings.buttons)
        end)
      end,
      pointer = pointer,
      style = style.resolve(state.themes:current(), settings.style, styleOverrides),
      styleOverrides = styleOverrides,
      input = frameInput,
      -- A new beam appears with its first engaged update rather than flashing over another scene.
      visibility = 0,
      icon = dragIcon.new(),
      iconShaders = state.iconShaders,
      dead = false,
      update = function(self: Beam, surfaces: { read [number]: Surface }): ()
        if self.dead or not state.active then
          return
        end
        state.refreshStyle()
        local sampled = self.readInput(self.hand)
        if not sampled then
          gripBlocked = true
          pipeline.reset(gains)
          drove = false
          previousRaw = nil
          lockState = triggerLock.ready()
          target.input = nil
          target.visibility = 0
          if not withdrawn then
            withdrawn = true
            self.pointer:withdraw()
          end
          return
        end
        -- Tracking loss ends a spatial gesture; a held grip cannot start it again in a new coordinate frame.
        if not sampled.grip then
          gripBlocked = false
        elseif gripBlocked then
          sampled = {
            origin = sampled.origin,
            direction = sampled.direction,
            pose = sampled.pose,
            directPose = sampled.directPose,
            trigger = sampled.trigger,
            buttons = sampled.buttons,
            grip = false,
            scrollX = sampled.scrollX,
            scrollY = sampled.scrollY,
            dt = sampled.dt,
          }
        end
        local driving = self.pointer.session ~= nil
        local dt = sampled.dt
        if (drove and not driving) or (type(dt) == 'number' and dt > settings.resetAfter) then
          pipeline.reset(gains)
        end
        drove = driving
        local filtered = pipeline.update(gains, sampled, state.precise(), driving)
        -- A trigger press on a drag control, such as a slider or a dial, must keep moving the ray, so the press never
        -- locks. The hit is the one the pointer last reported, which is the surface the press starts on. The query
        -- runs only where a lock could begin, so a held drag never repeats the tree walk.
        local hovered, hitX, hitY = self.pointer.hovered, self.pointer.hitX, self.pointer.hitY
        local dragPress = false
        if
          lockState.kind == 'ready'
          and sampled.trigger ~= nil
          and sampled.trigger > lockSettings.threshold
          and not sampled.grip
          and self.pointer.session == nil
          and hovered
          and hovered.triggerDrags
          and hitX
          and hitY
        then
          dragPress = hovered:triggerDrags(hitX, hitY) == true
        end
        local frame, nextLock = triggerLock.update(lockState, {
          raw = sampled,
          filtered = filtered,
          previous = target.input,
          previousRaw = previousRaw,
          hovered = hovered,
          manipulating = self.pointer.session ~= nil,
          surfaces = surfaces,
          resetAfter = settings.resetAfter,
          dragPress = dragPress,
        }, lockSettings)
        lockState = nextLock
        previousRaw = { origin = sampled.origin, direction = sampled.direction }
        target.input = frame
        withdrawn = false
        -- A release frame still delivers to the surface, so a ray stands down only after a whole idle frame.
        local near, holding = interactionService:isNear(self.hand), held(frame)
        local releasing = wasHeld
        if not near then
          standing = false
        elseif not standing and self.pointer.session == nil and not holding and not wasHeld then
          standing = true
        end
        wasHeld = holding
        local before = self.pointer.hovered
        -- A ray that stands down hovers nothing and presses nothing, so a trigger pulled while the fingertip is
        -- near does not reach any surface or count as a press on nothing.
        local delivered = frame
        if standing then
          local idle = table.clone(frame) :: any
          idle.buttons = {}
          idle.trigger = if frame.trigger then 0 else nil
          delivered = idle
        end
        self.pointer:update(delivered, if standing then {} else surfaces)
        dragIcon.observe(target.icon, self.pointer.hovered)
        target.visibility = visibility.step(target.visibility, {
          mode = settings.overlayBeam,
          overlaid = overlaid(),
          engaged = self.pointer.hovered ~= nil or self.pointer.session ~= nil or holding or releasing,
          dt = frame.dt,
          fadeOut = settings.fadeOut,
        })
        if self.pointer.hovered ~= before then
          self:vibrate()
        end
      end,
      draw = function(self: Beam, pass: Pass): ()
        if self.dead or not state.active or standing or target.visibility <= 0 then
          return
        end
        state.refreshStyle()
        passState.withRestore(pass, function(): ()
          settings.draw(self, pass, draw.laser)
        end)
      end,
      vibrate = function(self: Beam): boolean
        if self.dead then
          return false
        end
        return pulse { strength = self.style.hapticStrength, duration = self.style.hapticDuration }
      end,
      -- The release runs on the caller's stack, so a failure is attributed to that caller.
      destroy = function(self: Beam): boolean
        if self.dead then
          return false
        end
        local effect = cleanupEffect
        cleanupEffect = nil
        local ok, failure = pcall(destroy, state, target)
        if effect then
          effect:dispose()
        end
        if not ok then
          error(failure, 0)
        end
        return true
      end,
    }
    state.lasers[#state.lasers + 1] = target
    return target, function(): ()
      cleanupEffect = nil
      destroy(state, target)
    end
  end)
  if not created.dead then
    cleanupEffect = acquired
  end
  return created
end

local function build(context: plugin.Context, settings: Settings): Service
  -- The published service is revoked with this activation, so its methods need no liveness guard. Lasers
  -- outlive the call that made them, so they check the activation themselves.
  local themes = context:require(theme.capability)
  -- The theme service resolves a new table on each change, so its identity tells a change apart.
  local applied: theme.Theme? = nil
  local bound = registrations.connect(context, 'laser/bindings', bindingSpecs(settings))
  -- Either hand's lower face button holds the precision modifier for both lasers. Tracking is not consulted, so a hold
  -- that spans a tracking loss stays one hold.
  local function precise(): boolean
    local headset = lovr.headset
    if not headset or not bound:applies('precision', 'controllers') then
      return false
    end
    for _, hand in HANDS do
      if input.faceButton(headset, hand, settings.faceButtons.lower) then
        return true
      end
    end
    return false
  end
  local state: ProviderState
  local function refreshStyle(): ()
    if not state.active or not context:active() then
      return
    end
    local current = themes:current()
    if applied == current then
      return
    end
    for _, target in ipairs(state.lasers) do
      target.style = style.resolve(current, settings.style, target.styleOverrides)
    end
    applied = current
  end
  state = {
    active = true,
    context = context,
    lasers = {},
    iconShaders = clientPixels.shaders(context, function(): boolean
      return state.active
    end),
    themes = themes,
    refreshStyle = refreshStyle,
    precise = precise,
  }
  context:effect(function(): () -> ()
    return function(): ()
      state.active = false
      for _, target in ipairs(live(state)) do
        target:destroy()
      end
      state.lasers = {}
    end
  end)
  local service = {
    inspect = function(_self: Service): inspection.Snapshot
      local result: { inspection.Registration } = {}
      local ownedSeats = 0
      for _, target in ipairs(state.lasers) do
        if target.ownsSeat and not target.seat.dead then
          ownedSeats += 1
        end
        result[#result + 1] = inspection.registration(
          'laser',
          'laser.attach',
          target.owner,
          target.hand,
          state.active and context:owns(target.owner) and not target.dead,
          {
            hand = target.hand,
            device = target.device,
            seatId = target.seat.id,
            seatDead = target.seat.dead,
            ownsSeat = target.ownsSeat,
            input = target.input ~= nil,
          }
        )
      end
      return inspection.snapshot(
        result,
        { active = state.active, ownedSeats = ownedSeats },
        { 'input sampling and vibration require callbacks' }
      )
    end,
    -- A hand has one laser: attach answers the owner's own, makes one for a free hand, and raises for a hand
    -- another owner holds.
    attach = function(_self: Service, owner: Owner, options: Options?): { Laser }
      state.context:checkOwner(owner)
      local held: { [Hand]: MutableLaser } = {}
      for _, target in ipairs(state.lasers) do
        if not target.dead then
          if target.owner ~= owner then
            error("laser: the '" .. target.hand .. "' hand already has a laser another owner holds", 2)
          end
          held[target.hand] = target
        end
      end
      local attached: { Laser } = {}
      for _, hand in ipairs(HANDS) do
        attached[#attached + 1] = held[hand] or makeLaser(state, settings, owner, hand, options)
      end
      return attached
    end,
    update = function(_self: Service, surfaces: { read [number]: Surface }): ()
      for _, target in ipairs(live(state)) do
        target:update(surfaces)
      end
    end,
    draw = function(_self: Service, pass: Pass): ()
      for _, target in ipairs(live(state)) do
        target:draw(pass)
      end
    end,
    faceButton = function(_self: Service, hand: Hand, role: contracts.FaceButton): boolean
      if hand ~= 'left' and hand ~= 'right' then
        error('laser faceButton: the hand is left or right, not ' .. tostring(hand), 2)
      end
      if role ~= 'lower' and role ~= 'upper' then
        error('laser faceButton: the role is lower or upper, not ' .. tostring(role), 2)
      end
      local headset = lovr.headset
      if not headset then
        return false
      end
      return input.faceButton(
        headset,
        hand,
        if role == 'lower' then settings.faceButtons.lower else settings.faceButtons.upper
      )
    end,
  }
  refreshStyle()
  return service
end

return plugin.provider<<Config, Settings, Service>> {
  name = 'laser',
  capability = contracts.capability,
  requires = { interaction.capability, theme.capability },
  schema = config.schema,
  migrateSaved = config.migrateSaved,
  build = build,
}
