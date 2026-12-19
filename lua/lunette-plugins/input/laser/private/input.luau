-- Headset input uses each hand's pointing pose and controller. Per-laser readers can replace it.

local lunette = require '@lunette'
local contracts = require '@lunette-contracts/laser'
local interaction = require '@lunette-contracts/interaction'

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

-- Reads one frame of a hand, or nothing while the hand is not tracked.
function input.fromHeadset(hand: Hand, headset: HeadsetModule, mappings: { read [number]: Mapping }): Input?
  local device = devices[hand]
  if not headset.isTracked(device) then
    return nil
  end

  local controller = controllers[hand]
  local buttons: { [lunette.PointerButton]: boolean } = {}
  for index = 1, #mappings do
    local mapping = mappings[index]
    if headset.isDown(controller, mapping.control) then
      buttons[mapping.button] = true
    end
  end
  local scrollX, scrollY = headset.getAxis(controller, 'thumbstick')
  local poseX, poseY, poseZ, angle, axisX, axisY, axisZ = headset.getPose(device)
  return {
    pose = lovr.math.newMat4(poseX, poseY, poseZ, angle, axisX, axisY, axisZ),
    origin = vector.pack(headset.getPosition(device)),
    direction = vector.pack(headset.getDirection(device)),
    trigger = headset.getAxis(controller, 'trigger'),
    buttons = buttons,
    grip = headset.isDown(controller, 'grip') or false,
    scrollX = scrollX or 0,
    scrollY = scrollY or 0,
    dt = headset.getDeltaTime(),
  }
end

input.devices = devices
input.controllers = controllers

return input
