-- The bindings that the laser registers: press, scroll, and precision. The press binding's controller controls follow
-- the button mappings: every mapped button presses its pointer button, and a face button must have a role so that a
-- binding can name it. A tracked hand presses by pinching and scrolls toolkit content by a pinch drag, so its pinch tap
-- presses and its pinch drag scrolls. docs/users/bindings/laser.md is generated from them.
local bindings = require '@lunette-contracts/bindings'
local input = require './input'

local specs = {}

function specs.of(buttons: { read [number]: input.Mapping }, faces: input.FaceButtons): { bindings.Spec }
  local controls: { bindings.ControllerControl } = {}
  for index, mapping in buttons do
    local control = input.bindingControl(mapping.control, faces)
    if not control then
      error(`laser: buttons[{index}] maps the face button {mapping.control}, which faceButtons gives no role`, 0)
    end
    if not table.find(controls, control) then
      controls[#controls + 1] = control
    end
  end
  local press: bindings.Spec = {
    name = 'press',
    title = 'Press',
    description = 'Presses the primary button on the content under the ray, and drags while held.',
    context = 'always',
    controllers = if #controls > 0
      then {
        inputs = {
          {
            kind = 'controller',
            controls = controls,
            gestures = { 'tap', 'drag' },
            surfaces = { 'content' },
          },
        },
      }
      else nil,
    hands = {
      inputs = { { kind = 'hand', controls = { 'pinch' }, gestures = { 'tap' }, surfaces = { 'content' } } },
    },
  }
  local scroll: bindings.Spec = {
    name = 'scroll',
    title = 'Scroll',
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
    hands = {
      label = 'Pinch drag on toolkit content that scrolls by dragging',
      inputs = { { kind = 'hand', controls = { 'pinch' }, gestures = { 'drag' }, surfaces = { 'content' } } },
    },
  }
  local precision: bindings.Spec = {
    name = 'precision',
    title = 'Slow down',
    description = 'Reduces the gain of the ray, of a grab, and of its thumbstick axes, and suspends alignment snapping, '
      .. 'while held.',
    context = 'always',
    controllers = {
      label = "Hold either hand's lower face button",
      inputs = { { kind = 'controller', controls = { 'lower-face' }, gestures = { 'hold' } } },
    },
  }
  return { press, scroll, precision }
end

return specs
