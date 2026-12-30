-- Owns pointer button edges, surface capture, and independent native button inverses.
local lunette = require '@lunette'
local contracts = require '@lunette-contracts/interaction'
local vocabulary = require '@lunette-contracts/vocabulary'
local cleanup = require '@lunette-plugins/lifecycle/cleanup'

local input = {}

local CLEANUP = 'interaction: pointer cleanup'

type Pointer = contracts.Pointer
type Surface = contracts.Surface
type Button = lunette.PointerButton
type Inverse = () -> ()
export type Capture = {
  surface: Surface,
  onPointer: (Surface, contracts.PointerEvent) -> (),
  x: number?,
  y: number?,
  inside: boolean,
}
export type NativePress = { sink: lunette.Sink, surface: Surface? }

export type State = {
  dead: boolean,
  failed: boolean,
  generation: number,
  withdrawing: boolean,
  seat: lunette.Seat?,
  hovered: Surface?,
  hoveredSink: lunette.Sink?,
  hitX: number?,
  hitY: number?,
  distance: number?,
  held: { [Button]: boolean },
  pressed: { [Button]: boolean },
  blocked: { [Button]: boolean },
  -- The buttons whose held press a mechanism took.
  taken: { [Button]: boolean },
  quarantined: boolean,
  captures: { [Button]: Capture },
  pendingCaptures: { [Capture]: { reason: contracts.CancelReason? } },
  pressedSink: { [Button]: NativePress },
  -- The provider's side of the pointer, made at its first use.
  host: Host?,
}

export type Host = {
  read live: () -> boolean,
  read allowed: (lunette.Sink?, Surface?) -> boolean,
  read focus: (lunette.Sink) -> (),
  -- Presses the modifiers that the user holds on a sink that is about to receive a physical mouse's button or wheel. It
  -- does nothing for another kind of pointer.
  read lead: (lunette.Sink) -> (),
  -- Whether the pointer gives a pressed sink focus before the button, so that the held modifiers can reach it first.
  read focusesFirst: boolean,
  read hoveredByAnother: (Surface) -> boolean,
  -- Whether a plugin holds the host desktop's cursor, so a hovering pointer leaves it where it is.
  read hostCursorHeld: () -> boolean,
  -- Tells press observers that a button went down, on the surface it pressed or on nothing.
  read pressed: (Surface?) -> (),
}
export type Sample = { held: { [Button]: boolean }, down: { [Button]: boolean } }

local POINTER_DESTROYED: contracts.CancelReason = 'pointer-destroyed'
local SURFACE_DEAD: contracts.CancelReason = 'surface-dead'
local SURFACE_WITHDRAWN: contracts.CancelReason = 'surface-withdrawn'

local function seatLive(state: State): boolean
  return not state.seat or not state.seat.dead
end

local function finite(value: number?, field: string): ()
  if value ~= nil and (type(value) ~= 'number' or value ~= value or math.abs(value) == math.huge) then
    error('interaction: ' .. field .. ' is a finite number', 0)
  end
end

function input.coordinates(x: number?, y: number?, distance: number?): ()
  finite(x, 'surface x')
  finite(y, 'surface y')
  finite(distance, 'surface distance')
end

function input.cancelReason(reason: contracts.CancelReason): ()
  if
    reason ~= 'tracking-loss'
    and reason ~= 'pointer-destroyed'
    and reason ~= 'surface-dead'
    and reason ~= 'surface-withdrawn'
    and reason ~= 'provider-replaced'
    and reason ~= 'hidden'
    and reason ~= 'control-removed'
    and reason ~= 'disabled'
    and reason ~= 'session'
  then
    error('interaction: cancellation reason is one of the declared reasons, not ' .. tostring(reason), 0)
  end
end

-- Every sample of every pointer is checked, so a value is named only once it is known to be wrong. A sum of numbers times
-- zero is zero only if each of them is finite.
local function checkVector(value: vector, name: string): ()
  if type(value) ~= 'vector' then
    error('interaction: input ' .. name .. ' is a vector', 0)
  end
  if (value.x + value.y + value.z) * 0 ~= 0 then
    finite(value.x, 'input ' .. name .. '.x')
    finite(value.y, 'input ' .. name .. '.y')
    finite(value.z, 'input ' .. name .. '.z')
  end
end

local function checkPose(pose: Mat4?, name: string): ()
  if pose == nil then
    return
  end
  local a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p = pose:unpack(true)
  if (a + b + c + d + e + f + g + h + i + j + k + l + m + n + o + p) * 0 ~= 0 then
    local components: { number } = { pose:unpack(true) }
    for index, component in components do
      finite(component, `input {name}[{index}]`)
    end
  end
end

function input.validate(frame: contracts.Input): ()
  checkVector(frame.origin, 'origin')
  checkVector(frame.direction, 'direction')
  finite(frame.depth, 'input depth')
  finite(frame.trigger, 'input trigger')
  if frame.trigger ~= nil and (frame.trigger < 0 or frame.trigger > 1) then
    error('interaction: input trigger ranges from 0 to 1', 0)
  end
  finite(frame.scrollX, 'input scrollX')
  finite(frame.scrollY, 'input scrollY')
  finite(frame.dt, 'input dt')
  if frame.moved ~= nil and type(frame.moved) ~= 'boolean' then
    error('interaction: input moved is a boolean', 0)
  end
  if frame.dt and frame.dt < 0 then
    error('interaction: input dt is nonnegative', 0)
  end
  checkPose(frame.pose, 'pose')
  checkPose(frame.directPose, 'directPose')
  if type(frame.grip) ~= 'boolean' or type(frame.buttons) ~= 'table' then
    error('interaction: input has a boolean grip and a button table', 0)
  end
  for button, pressed in frame.buttons do
    if not table.find(vocabulary.POINTER_BUTTONS, button) or type(pressed) ~= 'boolean' then
      error('interaction: input buttons contain only pointer button booleans', 0)
    end
  end
end

local function hasCapture(state: State, surface: Surface): boolean
  for _, capture in pairs(state.captures) do
    if capture.surface == surface then
      return true
    end
  end
  return false
end

local function notify(surface: Surface, event: contracts.PointerEvent): ()
  local callback = surface.onPointer
  if callback then
    callback(surface, table.freeze(event))
  end
end

-- The inverses of an operation that detached nothing.
local NOTHING: { Inverse } = table.freeze({} :: { Inverse })

local function detachButton(
  state: State,
  pointer: Pointer,
  button: Button,
  reason: contracts.CancelReason?,
  ui: boolean,
  native: boolean
): { Inverse }
  local capture = if ui then state.captures[button] else nil
  local press = if native then state.pressedSink[button] else nil
  if
    not reason
    and (
      (capture and capture.surface.dead)
      or (press and ((press.surface and press.surface.dead) or press.sink.dead or not seatLive(state)))
    )
  then
    reason = SURFACE_DEAD
  end
  if ui then
    state.captures[button] = nil
  end
  if native then
    state.pressedSink[button] = nil
  end
  if not state.captures[button] and not state.pressedSink[button] then
    state.pressed[button] = nil
  end
  if reason and (capture or press) and state.held[button] then
    state.blocked[button] = true
  end
  local inverses: { Inverse } = {}
  if capture then
    local handler = capture.onPointer
    local pending: { reason: contracts.CancelReason? } = { reason = reason }
    state.pendingCaptures[capture] = pending
    inverses[#inverses + 1] = function()
      if state.pendingCaptures[capture] ~= pending then
        return
      end
      state.pendingCaptures[capture] = nil
      local currentReason: contracts.CancelReason? = pending.reason
      if not currentReason then
        if pointer.dead or state.dead then
          currentReason = POINTER_DESTROYED
        elseif capture.surface.dead or (press and (press.sink.dead or not seatLive(state))) then
          currentReason = SURFACE_DEAD
        end
      end
      if currentReason ~= nil then
        local cancelReason: contracts.CancelReason = currentReason
        local event: contracts.PointerEvent = {
          kind = 'cancel',
          pointer = pointer,
          button = button,
          reason = cancelReason,
          x = capture.x,
          y = capture.y,
          inside = capture.inside,
          captured = true,
        }
        handler(capture.surface, table.freeze(event))
      else
        local event: contracts.PointerEvent = {
          kind = 'release',
          pointer = pointer,
          button = button,
          x = capture.x,
          y = capture.y,
          inside = capture.inside,
          captured = true,
        }
        handler(capture.surface, table.freeze(event))
      end
    end
  end
  if press then
    inverses[#inverses + 1] = function()
      -- The host's button and a seat outlive the monitor or the window that took the press, so its sink still takes the
      -- release. A dead sink that refuses it has nothing left to hold.
      local sink = press.sink
      local seat = if seatLive(state) then state.seat else nil
      if seatLive(state) or sink.domain == 'host' then
        local ok, released = pcall(function(): boolean
          return sink:button(button, false, seat)
        end)
        if not sink.dead and (not ok or released == false) then
          state.failed = true
          error(
            'interaction: native button release: ' .. (if ok then 'sink refused release' else tostring(released)),
            0
          )
        end
      end
    end
  end
  return inverses
end

function input.detach(
  state: State,
  pointer: Pointer,
  surface: Surface?,
  reason: contracts.CancelReason,
  releaseNative: boolean?
): { Inverse }
  state.generation += 1
  for capture, pending in pairs(state.pendingCaptures) do
    if not pending.reason and (surface == nil or capture.surface == surface) then
      pending.reason = reason
    end
  end
  local inverses: { Inverse } = {}
  for _, button in ipairs(vocabulary.POINTER_BUTTONS) do
    local capture, press = state.captures[button], state.pressedSink[button]
    local ui = surface == nil or (capture ~= nil and capture.surface == surface)
    local native = releaseNative ~= false and (surface == nil or (press ~= nil and press.surface == surface))
    if ui or native then
      for _, inverse in ipairs(detachButton(state, pointer, button, reason, ui, native)) do
        inverses[#inverses + 1] = inverse
      end
    end
  end
  return inverses
end

-- Whether any button holds a surface or a sink, without which there is nothing to detach.
local function holding(state: State): boolean
  return next(state.captures) ~= nil or next(state.pressedSink) ~= nil
end

function input.resolve(state: State, pointer: Pointer, surfaces: { read [number]: Surface }): ()
  if not holding(state) then
    return
  end
  local inverses: { Inverse } = {}
  for _, button in ipairs(vocabulary.POINTER_BUTTONS) do
    local capture, press = state.captures[button], state.pressedSink[button]
    local surface = if capture then capture.surface else press and press.surface
    local reason: contracts.CancelReason? = nil
    if surface then
      if surface.dead then
        reason = SURFACE_DEAD
      elseif not table.find(surfaces :: any, surface) then
        reason = SURFACE_WITHDRAWN
      end
    end
    if not reason and press and (press.sink.dead or not seatLive(state)) then
      reason = SURFACE_DEAD
    end
    if reason then
      for _, inverse in ipairs(detachButton(state, pointer, button, reason, true, true)) do
        inverses[#inverses + 1] = inverse
      end
    end
  end
  cleanup.run(CLEANUP, inverses)
end

function input.observe(state: State, held: { read [Button]: boolean }): ()
  if not state.quarantined then
    return
  end
  for _, button in ipairs(vocabulary.POINTER_BUTTONS) do
    if held[button] == true then
      return
    end
  end
  state.quarantined = false
end

function input.sample(state: State, held: { read [Button]: boolean }): Sample
  local sample: Sample = { held = {}, down = {} }
  local allUp = true
  for _, button in ipairs(vocabulary.POINTER_BUTTONS) do
    local down = held[button] == true
    if down then
      allUp = false
      sample.held[button] = true
      if not state.held[button] and not state.blocked[button] and not state.quarantined then
        sample.down[button] = true
      end
    else
      state.blocked[button], state.taken[button] = nil, nil
    end
    state.held[button] = if down then true else nil
  end
  if state.quarantined and allUp then
    state.quarantined = false
  end
  return sample
end

-- Gives the buttons that went down in the sample to the mechanism that took their edge, until they are released.
function input.take(state: State, sample: Sample): ()
  for button in sample.down do
    state.blocked[button], state.taken[button] = true, true
  end
end

-- Whether a mechanism holds the press of a button that is still down.
function input.taken(state: State): boolean
  return next(state.taken) ~= nil
end

local function hoverInverses(state: State, pointer: Pointer, previous: Surface, host: Host): { Inverse }
  local x, y = state.hitX, state.hitY
  local captured = hasCapture(state, previous)
  local generation = state.generation
  local withdrawing = state.withdrawing or state.dead
  local sink = state.hoveredSink
  local handler = if sink then nil else previous.onPointer
  return {
    function()
      if previous.setHighlighted and not host.hoveredByAnother(previous) then
        previous:setHighlighted(false)
      end
    end,
    function()
      if sink and sink.domain == 'window' and not sink.dead and seatLive(state) then
        local leaving: lunette.Sink = sink
        local ok, left = pcall(function(): boolean
          return leaving:leave(state.seat)
        end)
        if not ok or left == false then
          state.failed = true
          error('interaction: native hover release: ' .. (if ok then 'sink refused leave' else tostring(left)), 0)
        end
      end
    end,
    function()
      if not withdrawing and (not host.live() or state.generation ~= generation) then
        return
      end
      if handler then
        local event: contracts.PointerEvent = {
          kind = 'leave',
          pointer = pointer,
          x = x,
          y = y,
          inside = false,
          captured = captured,
        }
        handler(previous, table.freeze(event))
      end
    end,
  }
end

function input.clearHover(state: State, pointer: Pointer, host: Host): { Inverse }
  local previous = state.hovered
  local inverses = if previous then hoverInverses(state, pointer, previous, host) else {}
  state.hovered, state.hoveredSink, state.hitX, state.hitY, state.distance = nil, nil, nil, nil, nil
  return inverses
end

function input.hover(
  state: State,
  pointer: Pointer,
  hit: Surface?,
  x: number?,
  y: number?,
  distance: number?,
  sink: lunette.Sink?,
  host: Host
): ()
  if not host.allowed(sink, hit) then
    sink = nil
  end
  local previous = state.hovered
  local inverses = if previous and (previous ~= hit or state.hoveredSink ~= sink)
    then hoverInverses(state, pointer, previous, host)
    else {}
  state.hovered, state.hoveredSink, state.hitX, state.hitY, state.distance = hit, sink, x, y, distance
  if previous == hit and #inverses == 0 then
    return
  end
  local generation = state.generation
  if hit then
    inverses[#inverses + 1] = function()
      if host.live() and state.generation == generation and not hit.dead and hit.setHighlighted then
        hit:setHighlighted(true)
      end
    end
    inverses[#inverses + 1] = function()
      if not sink and host.live() and state.generation == generation and not hit.dead and host.allowed(nil, hit) then
        notify(hit, {
          kind = 'enter',
          pointer = pointer,
          x = x,
          y = y,
          inside = true,
          captured = hasCapture(state, hit),
        })
      end
    end
  end
  cleanup.run(CLEANUP, inverses)
end

local function press(
  state: State,
  pointer: Pointer,
  button: Button,
  sink: lunette.Sink?,
  surface: Surface?,
  host: Host
): ()
  state.pressed[button] = true
  local generation = state.generation
  if not host.allowed(sink, surface) then
    state.blocked[button] = true
    return
  end
  host.pressed(if sink then nil else surface)
  if not host.live() or state.generation ~= generation or not host.allowed(sink, surface) then
    return
  end
  if sink then
    if not sink.dead and seatLive(state) then
      if host.focusesFirst then
        host.focus(sink)
        host.lead(sink)
        if not host.live() or state.generation ~= generation or sink.dead or not host.allowed(sink, surface) then
          return
        end
      end
      state.pressedSink[button] = { sink = sink, surface = surface }
      sink:button(button, true, state.seat)
      -- After the button too, because a press outside a popup ends the keyboard grab that refused the focus before it.
      if host.live() and state.generation == generation and state.pressedSink[button] then
        host.focus(sink)
      end
    end
  elseif surface and not surface.dead then
    local handler = surface.onPointer
    if handler then
      local capture: Capture = {
        surface = surface,
        onPointer = handler,
        x = state.hitX,
        y = state.hitY,
        inside = state.hovered == surface,
      }
      state.captures[button] = capture
      local event: contracts.PointerEvent = {
        kind = 'press',
        pointer = pointer,
        button = button,
        x = capture.x,
        y = capture.y,
        inside = capture.inside,
        captured = true,
      }
      handler(surface, table.freeze(event))
    end
  end
end

-- Moves the captures held on one surface to another. The new capture has no position until the next motion.
function input.transfer(state: State, from: Surface, to: Surface): boolean
  if to.dead or not to.onPointer then
    return false
  end
  local moved = false
  for button, capture in state.captures do
    if capture.surface == from then
      state.captures[button] = { surface = to, onPointer = to.onPointer, x = nil, y = nil, inside = false }
      moved = true
    end
  end
  return moved
end

function input.revoke(state: State, pointer: Pointer, host: Host, changed: Surface?, sink: lunette.Sink?): { Inverse }
  local function denied(target: Surface?, native: lunette.Sink?): boolean
    return not host.allowed(native, target)
      or (changed ~= nil and target == changed)
      or (sink ~= nil and native == sink)
  end
  local inverses: { Inverse } = {}
  for _, button in ipairs(vocabulary.POINTER_BUTTONS) do
    local capture, press = state.captures[button], state.pressedSink[button]
    local surface = if capture then capture.surface else press and press.surface
    if denied(surface, press and press.sink) then
      state.generation += 1
      for _, inverse in ipairs(detachButton(state, pointer, button, 'disabled', true, true)) do
        inverses[#inverses + 1] = inverse
      end
    end
  end
  if state.hovered and denied(state.hovered, state.hoveredSink) then
    state.generation += 1
    for _, inverse in ipairs(input.clearHover(state, pointer, host)) do
      inverses[#inverses + 1] = inverse
    end
  end
  return inverses
end

function input.releases(state: State, pointer: Pointer, sample: Sample): { Inverse }
  if not holding(state) then
    for _, button in ipairs(vocabulary.POINTER_BUTTONS) do
      if not sample.held[button] then
        state.pressed[button] = nil
      end
    end
    return NOTHING
  end
  local releases: { Inverse } = {}
  for _, button in ipairs(vocabulary.POINTER_BUTTONS) do
    if not sample.held[button] then
      for _, inverse in ipairs(detachButton(state, pointer, button, nil, true, true)) do
        releases[#releases + 1] = inverse
      end
    end
  end
  return releases
end

function input.buttons(
  state: State,
  pointer: Pointer,
  sample: Sample,
  sink: lunette.Sink?,
  surface: Surface?,
  host: Host,
  allowPress: boolean?
): ()
  local generation = state.generation
  cleanup.run(CLEANUP, input.releases(state, pointer, sample))
  for _, button in ipairs(vocabulary.POINTER_BUTTONS) do
    if not host.live() or state.generation ~= generation then
      return
    end
    if allowPress ~= false and sample.down[button] and not state.blocked[button] and not state.quarantined then
      press(state, pointer, button, sink, surface, host)
    end
  end
end

function input.setButton(state: State, pointer: Pointer, given: contracts.ButtonState, host: Host): ()
  if type(given.pressed) ~= 'boolean' then
    error('interaction: setButton pressed is a boolean', 0)
  end
  local button = given.button or 'left'
  local wasHeld = state.held[button] == true
  state.held[button] = if given.pressed then true else nil
  if not given.pressed then
    state.blocked[button], state.taken[button] = nil, nil
    cleanup.run(CLEANUP, detachButton(state, pointer, button, nil, true, true))
  elseif not wasHeld and not state.blocked[button] and not state.quarantined then
    press(state, pointer, button, given.sink, given.surface, host)
  end
end

local function anyDown(buttons: { read [Button]: boolean }): boolean
  for _, down in buttons do
    if down then
      return true
    end
  end
  return false
end

function input.motion(
  state: State,
  pointer: Pointer,
  frame: contracts.Input,
  hit: Surface?,
  sink: lunette.Sink?,
  reach: number,
  host: Host
): ()
  local generation = state.generation
  local captures = table.clone(state.captures)
  local length = frame.direction:length()
  local ray = if length > 0 then frame.direction * (1 / length) else frame.direction
  for _, button in ipairs(vocabulary.POINTER_BUTTONS) do
    local capture = captures[button]
    if capture and not capture.surface.dead and host.allowed(nil, capture.surface) then
      local target = capture.surface
      local x, y, distance = target:raycast(frame.origin, ray)
      if not host.live() or state.generation ~= generation then
        return
      end
      input.coordinates(x, y, distance)
      local inside = x ~= nil and y ~= nil and distance ~= nil and distance <= reach
      if target.project then
        x, y, distance = target:project(frame.origin, ray)
      end
      if not host.live() or state.generation ~= generation then
        return
      end
      input.coordinates(x, y, distance)
      if state.captures[button] == capture then
        capture.x, capture.y, capture.inside = x, y, inside
      end
    end
  end
  if hit and not hit.dead and host.allowed(sink, hit) then
    if sink then
      local kept = sink.domain == 'host' and host.hostCursorHeld() and not anyDown(frame.buttons)
      if not sink.dead and seatLive(state) and state.hitX and state.hitY and not kept then
        sink:pointer(state.hitX, state.hitY, state.seat)
      end
    elseif hit.onPointer then
      notify(hit, {
        kind = 'move',
        pointer = pointer,
        x = state.hitX,
        y = state.hitY,
        inside = true,
        captured = hasCapture(state, hit),
      })
    end
  end
  for _, button in ipairs(vocabulary.POINTER_BUTTONS) do
    if not host.live() or state.generation ~= generation then
      return
    end
    local capture = captures[button]
    if
      capture
      and state.captures[button] == capture
      and not capture.surface.dead
      and host.allowed(nil, capture.surface)
    then
      local event: contracts.PointerEvent = {
        kind = 'move',
        pointer = pointer,
        button = button,
        x = capture.x,
        y = capture.y,
        inside = capture.inside,
        captured = true,
      }
      capture.onPointer(capture.surface, table.freeze(event))
    end
  end
end

function input.scroll(
  state: State,
  pointer: Pointer,
  hit: Surface?,
  sink: lunette.Sink?,
  dx: number,
  dy: number,
  host: Host
): ()
  if not host.allowed(sink, hit) or (dx == 0 and dy == 0) then
    return
  end
  if sink then
    if not sink.dead and seatLive(state) then
      host.lead(sink)
      sink:scroll(dx, dy, state.seat)
    end
  elseif hit and not hit.dead and hit.onPointer then
    notify(hit, {
      kind = 'scroll',
      pointer = pointer,
      x = state.hitX,
      y = state.hitY,
      inside = true,
      captured = hasCapture(state, hit),
      dx = dx,
      dy = dy,
    })
  end
end

return input
