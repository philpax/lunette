-- What the controls of an interactor do during a grab besides carrying the target: the depth and yaw axes, and the
-- double-tap that cancels. The laser maps the face-button roles to a controller's buttons and holds the precision
-- modifier, so without a laser provider a controller has the axes alone.
local interaction = require '@lunette-contracts/interaction'
local laser = require '@lunette-contracts/laser'
local stick = require './stick'
local doubleTap = require './double-tap'

local controls = {}

-- The axis that a controller's thumbstick drives, and the taps of its cancel gesture.
export type State = {
  axis: stick.Axis?,
  read taps: doubleTap.DoubleTap,
}

local HANDS: { laser.Hand } = { 'left', 'right' }

function controls.new(): State
  return { axis = nil, taps = doubleTap.new() }
end

-- Whether the hand that the pointer belongs to double-taps its upper face button. `applies` is whether the cancel
-- binding applies now.
function controls.cancelled(
  state: State,
  lasers: laser.Service?,
  pointer: interaction.Pointer,
  applies: boolean,
  dt: number
): boolean
  if not lasers or pointer.kind ~= 'controller' then
    return false
  end
  for _, hand in HANDS do
    if lasers:pointer(hand) == pointer then
      return doubleTap.step(state.taps, lasers:faceButton(hand, 'upper'), applies, dt)
    end
  end
  return false
end

-- The outputs of the depth axis and the yaw axis. A controller's thumbstick drives one of them at a time, at the
-- precision fraction while that modifier is held, and the mouse's wheel is the depth axis.
function controls.axes(
  state: State,
  lasers: laser.Service?,
  pointer: interaction.Pointer,
  input: interaction.Input
): (number, number)
  local x, y = input.scrollX or 0, input.scrollY or 0
  if pointer.kind == 'mouse' then
    return y, 0
  elseif pointer.kind ~= 'controller' then
    return 0, 0
  end
  local axis, output = stick.read(state.axis, x, y, pointer.tuning.scrollDeadZone)
  state.axis = axis
  output *= (if lasers then lasers:precision() else nil) or 1
  if axis == 'yaw' then
    return 0, output
  end
  return output, 0
end

return controls
