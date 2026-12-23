-- One hand's laser: its pointers, its seat, its gain pipeline and trigger lock, and its drawing. A hand is a controller
-- or a tracked bare hand, and the laser keeps a pointer of each kind, so a session keeps the kind of its interactor.
-- The pointer that the hand's current interactor drives is `pointer`; the other stays withdrawn.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local contracts = require '@lunette-contracts/laser'
local interaction = require '@lunette-contracts/interaction'
local theme = require '@lunette-contracts/theme'
local passState = require '@lunette-plugins/graphics/pass-state'
local clientPixels = require '@lunette-plugins/graphics/client-pixels'
local config = require '../config'
local input = require './input'
local draw = require './draw'
local pipeline = require './pipeline'
local rest = require './rest'
local triggerLock = require './trigger-lock'
local style = require './style'
local dragIcon = require './drag-icon'
local visibility = require './visibility'

local beam = {}

type Hand = contracts.Hand
type Input = contracts.Input
type Surface = contracts.Surface
type Beam = config.Beam
type Settings = config.Settings

export type Laser = {
  owner: contracts.Owner,
  hand: Hand,
  device: input.Device,
  controller: input.Device,
  seat: lunette.Seat,
  ownsSeat: boolean,
  readInput: (Hand) -> Input?,
  pointer: interaction.Pointer,
  -- The pointer of each interactor kind that the hand can be.
  pointers: { [interaction.InteractorKind]: interaction.Pointer },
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

export type State = {
  active: boolean,
  read context: plugin.Context,
  lasers: { Laser },
  read iconShaders: clientPixels.Shaders,
  read themes: theme.Service,
  read refreshStyle: () -> (),
  -- Whether the precision modifier is held, which slows every laser's pipeline.
  read precise: () -> boolean,
}

-- The interactor kinds a laser keeps a pointer for, in the order they are made and destroyed.
local KINDS: { interaction.InteractorKind } = { 'controller', 'hand' }

-- Pointer release errors are raised after the owned seat is released.
local function destroy(state: State, target: Laser): ()
  if target.dead then
    return
  end
  target.dead = true
  dragIcon.release(target.icon)
  local index = table.find(state.lasers, target)
  if index then
    table.remove(state.lasers, index)
  end
  local failure: unknown = nil
  for _, kind in KINDS do
    local pointer = target.pointers[kind]
    local released, problem = pcall(function(): ()
      if pointer then
        pointer:destroy()
      end
    end)
    if not released and failure == nil then
      failure = problem
    end
  end
  if target.ownsSeat and not target.seat.dead then
    target.seat:destroy()
  end
  if failure ~= nil then
    error(failure, 0)
  end
end

function beam.live(state: State): { Laser }
  local found: { Laser } = {}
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

-- Deflections below these are the slack of a control that nobody touches.
local TRIGGER_TOUCH = 0.1
local STICK_TOUCH = 0.3

-- Whether the user has a control of the hand's controller in use.
local function touched(hand: Hand, sampled: Input, faces: input.FaceButtons): boolean
  local headset = lovr.headset
  return held(sampled)
    or sampled.grip
    or (sampled.trigger or 0) > TRIGGER_TOUCH
    or math.max(math.abs(sampled.scrollX or 0), math.abs(sampled.scrollY or 0)) > STICK_TOUCH
    or (
      headset ~= nil and (input.faceButton(headset, hand, faces.lower) or input.faceButton(headset, hand, faces.upper))
    )
end

-- The hand's ray device now, which decides the pointer that the hand drives.
local function deviceOf(hand: Hand): input.Device
  local headset = lovr.headset
  return if headset then input.device(hand, headset) else input.devices[hand]
end

function beam.new(
  state: State,
  settings: Settings,
  owner: contracts.Owner,
  hand: Hand,
  options: contracts.Options?
): Laser
  local given: contracts.Options = options or {}
  local styleOverrides = style.overrides.parse(given.style or {}, 'laser style')
  state.refreshStyle()
  local lockSettings = triggerLock.resolve(given.triggerLock, settings.triggerLock)
  -- The hook runs, and its stages are checked, before anything is acquired, so a failure leaves nothing to release.
  local gains = pipeline.new(settings.stages(hand, config.baseStages(settings)))
  if not input.devices[hand] then
    error("laser: '" .. tostring(hand) .. "' is not a hand a laser is made for", 2)
  end
  local device = deviceOf(hand)

  local interactionService: interaction.Service = state.context:require(interaction.capability)
  local cleanupEffect: plugin.Effect? = nil
  local created, acquired = state.context:resource(owner, function(): (Laser, () -> ())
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
    local pointers: { [interaction.InteractorKind]: interaction.Pointer } = {}
    local made, failure = pcall(function(): ()
      for _, kind in KINDS do
        pointers[kind] = interactionService:newPointer(
          state.context,
          { kind = kind, seat = seat, tuning = given.tuning, vibrate = pulse }
        )
      end
    end)
    if not made then
      for _, kind in KINDS do
        local pointer = pointers[kind]
        if pointer then
          pcall(function(): ()
            pointer:destroy()
          end)
        end
      end
      if not given.seat and not seat.dead then
        seat:destroy()
      end
      error(failure, 0)
    end
    local previousRaw: triggerLock.RawAim? = nil
    local lockState: triggerLock.State = triggerLock.ready()
    -- The pointers withdrawn since they last updated.
    local withdrawn: { [interaction.Pointer]: boolean } = {}
    local gripBlocked = false
    local frameInput: Input? = nil
    -- Near beats far: while this hand's fingertip is reported near a surface, an idle ray stands down and hides. A ray
    -- that holds a button or a grab keeps going until it is idle.
    local standing = false
    local wasHeld = false
    -- The ray of a controller that the user put down stands down too, so that it neither hovers what it happens to point
    -- at nor takes the host desktop's one cursor from the mouse.
    local put = rest.new()
    local target: Laser

    local function withdraw(pointer: interaction.Pointer): ()
      if not withdrawn[pointer] then
        withdrawn[pointer] = true
        pointer:withdraw()
      end
    end

    -- Forgets the ray's motion and gesture, as tracking loss does. While the pointer drives a session, the gain
    -- offset that the session built up stays, so a hand that returns within the grace period does not jump the
    -- target; only the filter starts again, because its motion spans the gap.
    local function forget(driving: boolean): ()
      gripBlocked = true
      if driving then
        local filter = gains.stages.filter
        if filter then
          filter:reset()
        end
      else
        pipeline.reset(gains)
      end
      previousRaw = nil
      lockState = triggerLock.ready()
      target.input = nil
      target.visibility = 0
    end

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
      pointer = pointers[input.kind(device)],
      pointers = pointers,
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
        -- The hand changed between a controller and a bare hand, so the other pointer takes over as after tracking
        -- loss: the old one withdraws, which ends its gestures and loses its session's interactor.
        local now = deviceOf(self.hand)
        local current = pointers[input.kind(now)]
        if current ~= target.pointer then
          withdraw(target.pointer)
          forget(false)
          standing, wasHeld = false, false
          put = rest.new()
          target.pointer, target.device = current, now
        end
        local sampled = self.readInput(self.hand)
        if not sampled then
          forget(self.pointer.session ~= nil)
          withdraw(self.pointer)
          return
        end
        -- Tracking loss ends a spatial gesture; a held grip cannot start it again in a new coordinate frame. A grip
        -- that holds a session continues it, because tracking that returns within the grace period keeps the session.
        if not sampled.grip or self.pointer.session ~= nil then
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
        -- A long frame counts as no more than a gap in the samples, so a stall does not put a held controller down.
        local resting = target.pointer == pointers.controller
          and rest.update(
            put,
            settings.rest,
            sampled,
            driving or touched(self.hand, sampled, settings.faceButtons),
            math.min(dt or 0, settings.resetAfter)
          )
        if type(dt) == 'number' and dt > settings.resetAfter then
          pipeline.reset(gains)
        end
        local filtered = pipeline.update(gains, {
          input = sampled,
          precise = state.precise(),
          driving = driving,
          easeOut = settings.easeOut,
        })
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
        withdrawn[self.pointer] = nil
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
        local down = standing or resting
        if down then
          local idle = table.clone(frame) :: any
          idle.buttons = {}
          idle.trigger = if frame.trigger then 0 else nil
          delivered = idle
        end
        self.pointer:update(delivered, if down then {} else surfaces)
        dragIcon.observe(target.icon, self.pointer.hovered)
        target.visibility = visibility.step(target.visibility, {
          mode = settings.overlayBeam,
          overlaid = overlaid(),
          engaged = self.pointer.hovered ~= nil or self.pointer.session ~= nil or holding or releasing,
          dt = frame.dt,
          fadeOut = settings.fadeOut,
        })
        if self.pointer.hovered ~= before and not resting then
          self:vibrate()
        end
      end,
      draw = function(self: Beam, pass: Pass): ()
        if self.dead or not state.active or standing or put.resting or target.visibility <= 0 then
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
        local ok, problem = pcall(destroy, state, target)
        if effect then
          effect:dispose()
        end
        if not ok then
          error(problem, 0)
        end
        return true
      end,
    }
    -- The pointer of the kind that the hand is not has done nothing yet, so it counts as withdrawn without a call.
    for _, kind in KINDS do
      if pointers[kind] ~= target.pointer then
        withdrawn[pointers[kind]] = true
      end
    end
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

return beam
