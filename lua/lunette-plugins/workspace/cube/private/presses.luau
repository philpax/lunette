-- What pointers and fingertips do to the open switcher: a press on a tile takes the cursor there and drags it, the wheel or
-- the thumbstick moves it in depth, letting go chooses, and a press elsewhere closes. Every pointer drives its drag
-- through a session, as it drives a panel grab, so tracking loss, the precision modifier, and the host's capture end or
-- slow it alike. One press drags at a time.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local depth = require './depth'
local drag = require './drag'
local state = require './state'
local target = require './target'
local touch = require './touch'
local volume = require './volume'

local presses = {}

type Control = interaction.SessionControl
type Input = interaction.Input
type Open = state.Open
type Pointer = interaction.Pointer

-- What the presses act on.
export type Host = {
  read context: plugin.Context,
  read interaction: interaction.Service,
  read shape: volume.Shape,
  read open: () -> Open?,
  -- Moves the cursor to a cell on behalf of a pointer, or of a fingertip or a key without one.
  read move: (Open, vector, Pointer?) -> (),
  read choose: (Open) -> (),
  read close: () -> (),
  -- Closes the switcher when the step raises.
  read guarded: (string, () -> ()) -> (),
}

export type Edge = { read primary: boolean, read secondary: boolean, read grip: boolean, read scroll: boolean }

export type Presses = {
  read touches: touch.Touches,
  -- Moves the cursor by tiles, during a drag or without one.
  read step: (Open, vector, Pointer?) -> (),
  -- Handles what a pointer pressed or scrolled.
  read edge: (Pointer, Input, Edge) -> (),
  -- Follows the pointer that drags the cursor. The session that holds key routing passes a mouse's input here.
  read follow: (Control, Pointer, Input, { read [number]: interaction.Surface }) -> (),
}

-- Metres that a pinching hand moves towards or away from the user for one tile in depth. A bare hand has neither a wheel
-- nor a thumbstick.
local HAND_DEPTH = 0.07

function presses.new(host: Host): Presses
  local shape = host.shape
  local dragged = target.new()

  local function step(open: Open, offset: vector, pointer: Pointer?): ()
    local press = open.press
    if press then
      press.drag.base += offset
      host.move(open, drag.cell(press.drag), pointer)
    else
      host.move(open, open.cursor + offset, pointer)
    end
  end

  local function scroll(open: Open, pointer: Pointer, input: Input): ()
    local value, dt = input.scrollY or 0, input.dt or 0
    local steps = if pointer.kind == 'mouse'
      then depth.wheel(open.depth, value * dt)
      else depth.stick(open.depth, value, dt)
    if steps ~= 0 then
      step(open, vector.pack(0, 0, steps), pointer)
    end
  end

  local function handOf(open: Open, pointer: Pointer, input: Input): vector?
    local pose = input.directPose or input.pose
    return if pointer.kind == 'hand' and pose then state.point(open, vector.pack(pose:getPosition())) else nil
  end

  local function follow(
    _control: Control,
    pointer: Pointer,
    input: Input,
    _offered: { read [number]: interaction.Surface }
  ): ()
    local open = host.open()
    local press = if open then open.press else nil
    if not open or not press or press.kind ~= 'pointer' or press.pointer ~= pointer then
      return
    end
    host.guarded('drag', function(): ()
      if if press.holding == 'grip' then input.grip else input.buttons.left == true then
        scroll(open, pointer, input)
        local point = drag.onPlane(press.drag, state.ray(open, input.origin, input.direction))
        drag.follow(press.drag, point, handOf(open, pointer, input), shape.pitch, HAND_DEPTH)
        host.move(open, drag.cell(press.drag), pointer)
      else
        host.choose(open)
      end
    end)
  end

  -- Begins the session that a pointer drives, and answers it, or nil when the pointer cannot drive one.
  local function begin(open: Open, pointer: Pointer): Control?
    local routed = open.control
    if pointer.kind == 'mouse' then
      return if routed and routed:attach(pointer) then routed else nil
    end
    return host.interaction:begin(host.context, {
      target = dragged,
      interactor = pointer,
      onInput = follow,
      -- An interactor that lost tracking lets go without a choice.
      onEnded = function(ended: Control, _ending: interaction.Ending): ()
        local now = host.open()
        local press = if now then now.press else nil
        if now and press and press.kind == 'pointer' and press.control == ended then
          now.press = nil
        end
      end,
    })
  end

  local function edge(pointer: Pointer, input: Input, given: Edge): ()
    local open = host.open()
    if not open then
      return
    end
    host.guarded('press', function(): ()
      if given.scroll then
        scroll(open, pointer, input)
      end
      if not (given.primary or given.secondary or given.grip) then
        return
      end
      local origin, direction = state.ray(open, input.origin, input.direction)
      local tile, distance = volume.hit(shape, open.tiles, open.cursor, origin, direction)
      if not tile or not distance then
        host.close()
        return
      elseif open.press or not (given.primary or given.grip) then
        return
      end
      local press: state.PointerPress = {
        kind = 'pointer',
        drag = drag.new(tile.cell, origin + direction * distance, handOf(open, pointer, input)),
        pointer = pointer,
        holding = if given.grip then 'grip' else 'primary',
        control = nil,
      }
      open.press = press
      local control = begin(open, pointer)
      if not control then
        open.press = nil
        return
      end
      press.control = control
      host.move(open, tile.cell, pointer)
    end)
  end

  -- The drag of a hand's fingertip, while it holds the cursor.
  local function held(hand: touch.Hand): (Open?, drag.Drag?)
    local open = host.open()
    local press = if open then open.press else nil
    if open and press and press.kind == 'fingertip' and press.hand == hand then
      return open, press.drag
    end
    return nil, nil
  end

  local touches = touch.new {
    fingertip = function(hand: touch.Hand): vector?
      local open = host.open()
      local tip = if open then touch.fingertip(hand) else nil
      return if open and tip then state.point(open, tip) else nil
    end,
    near = function(hand: touch.Hand, near: boolean): ()
      host.interaction:reportNear(host.context, hand, near)
    end,
    press = function(hand: touch.Hand, tile: volume.Tile, point: vector): boolean
      local open = host.open()
      if not open or open.press then
        return false
      end
      open.press = { kind = 'fingertip', drag = drag.new(tile.cell, point), hand = hand }
      host.move(open, tile.cell)
      return true
    end,
    move = function(hand: touch.Hand, point: vector): ()
      local open, dragging = held(hand)
      if open and dragging then
        drag.follow(dragging, point, nil, shape.pitch, HAND_DEPTH)
        host.move(open, drag.cell(dragging))
      end
    end,
    release = function(hand: touch.Hand): ()
      local open = held(hand)
      if open then
        host.choose(open)
      end
    end,
    abandon = function(hand: touch.Hand): ()
      local open = held(hand)
      if open then
        open.press = nil
      end
    end,
  }

  return table.freeze { touches = touches, step = step, edge = edge, follow = follow }
end

return presses
