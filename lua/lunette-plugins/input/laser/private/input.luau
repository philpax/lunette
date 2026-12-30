-- Headset input uses each hand's controller and its aim pose, or a tracked bare hand and its pinch ray. Per-laser
-- readers can replace the reading, and the headset decides which interactor a hand is.

local lunette = require '@lunette'
local contracts = require '@lunette-contracts/laser'
local interaction = require '@lunette-contracts/interaction'
local bindings = require '@lunette-contracts/bindings'

local input = {}

export type Device =
  'hand/left/point'
  | 'hand/right/point'
  | 'hand/left/pinch'
  | 'hand/right/pinch'
  | 'hand/left'
  | 'hand/right'
type Hand = contracts.Hand
type Input = contracts.Input

export type Mapping = {
  read control: DeviceButton,
  read button: lunette.PointerButton,
}

local devices: { [string]: Device } = {
  left = 'hand/left/point',
  right = 'hand/right/point',
}

local controllers: { [string]: Device } = {
  left = 'hand/left',
  right = 'hand/right',
}

local pinches: { [string]: Device } = {
  left = 'hand/left/pinch',
  right = 'hand/right/pinch',
}

-- The interactor that each ray device belongs to: a controller's aim pose, or a tracked hand's pinch ray.
local kinds: { [Device]: interaction.InteractorKind } = {
  ['hand/left/point'] = 'controller',
  ['hand/right/point'] = 'controller',
  ['hand/left/pinch'] = 'hand',
  ['hand/right/pinch'] = 'hand',
}

-- Answers the interactor kind of a ray device, which a session uses to keep its interactors of one kind.
function input.kind(device: Device): interaction.InteractorKind
  local kind = kinds[device]
  if not kind then
    error("laser: '" .. device .. "' is not a ray device", 2)
  end
  return kind
end

-- The ray device of a hand: the pinch ray of a tracked bare hand, or otherwise the controller's aim pose. A hand that
-- reports a skeleton is a bare hand rather than a controller, as the UI host's fingertip reads it.
function input.device(hand: Hand, headset: HeadsetModule): Device
  local controller = controllers[hand]
  if
    headset.getSkeleton ~= nil
    and headset.isTracked(controller)
    and headset.isTracked(pinches[hand])
    and headset.getSkeleton(controller) ~= nil
  then
    return pinches[hand]
  end
  return devices[hand]
end

-- Reads one frame of a hand from its ray device, or nothing while the device is not tracked. A bare hand's pinch is
-- its trigger, which presses the primary button, and its grasp is its grip; it has no thumbstick to scroll with.
function input.fromHeadset(hand: Hand, headset: HeadsetModule, mappings: { read [number]: Mapping }): Input?
  local device = input.device(hand, headset)
  if not headset.isTracked(device) then
    return nil
  end

  local controller = controllers[hand]
  local bare = kinds[device] == 'hand'
  local buttons: { [lunette.PointerButton]: boolean } = {}
  if bare then
    if headset.isDown(controller, 'trigger') then
      buttons.left = true
    end
  else
    for index = 1, #mappings do
      local mapping = mappings[index]
      if headset.isDown(controller, mapping.control) then
        buttons[mapping.button] = true
      end
    end
  end
  local scrollX, scrollY = 0, 0
  if not bare then
    local x, y = headset.getAxis(controller, 'thumbstick')
    scrollX, scrollY = x or 0, y or 0
  end
  local poseX, poseY, poseZ, angle, axisX, axisY, axisZ = headset.getPose(device)
  return {
    pose = lovr.math.newMat4(poseX, poseY, poseZ, angle, axisX, axisY, axisZ),
    origin = vector.pack(headset.getPosition(device)),
    direction = vector.pack(headset.getDirection(device)),
    trigger = headset.getAxis(controller, 'trigger'),
    buttons = buttons,
    grip = headset.isDown(controller, 'grip') or false,
    scrollX = scrollX,
    scrollY = scrollY,
    dt = headset.getDeltaTime(),
  }
end

-- The profile buttons that act as each face-button role.
export type FaceButtons = {
  read lower: { read [number]: DeviceButton },
  read upper: { read [number]: DeviceButton },
}

-- Whether any of a face-button role's profile buttons is down on the hand's controller. Tracking is not consulted, so
-- a hold that spans a tracking loss stays one hold.
function input.faceButton(headset: HeadsetModule, hand: Hand, buttons: { read [number]: DeviceButton }): boolean
  local controller = controllers[hand]
  for index = 1, #buttons do
    if headset.isDown(controller, buttons[index]) then
      return true
    end
  end
  return false
end

local CONTROLS: { [string]: bindings.ControllerControl } = {
  trigger = 'trigger',
  thumbstick = 'thumbstick-press',
  thumbrest = 'thumbrest',
  thumbtap = 'thumbtap',
  touchpad = 'touchpad',
  grip = 'grip',
  menu = 'menu',
  dpup = 'dpad-up',
  dpdown = 'dpad-down',
  dpleft = 'dpad-left',
  dpright = 'dpad-right',
  shoulder = 'shoulder',
  nib = 'nib',
}

-- The control a binding names for a profile button: its face-button role where the face buttons name it, or the
-- button itself. A face button that neither role names has no binding control, and answers nil.
local function names(buttons: { read [number]: DeviceButton }, button: DeviceButton): boolean
  for index = 1, #buttons do
    if buttons[index] == button then
      return true
    end
  end
  return false
end

function input.bindingControl(button: DeviceButton, faces: FaceButtons): bindings.ControllerControl?
  if names(faces.lower, button) then
    return 'lower-face'
  elseif names(faces.upper, button) then
    return 'upper-face'
  end
  return CONTROLS[button]
end

input.devices = devices
input.controllers = controllers
input.pinches = pinches

return input
