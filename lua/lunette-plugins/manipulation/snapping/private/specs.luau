-- The bindings that snapping acts on, by input method. docs/users/bindings/desktop/snapping.md is generated from them.
-- A session that the mouse drives holds key routing, so the modifiers reach the session rather than the broker, and
-- the plugin reads them from the frame's key state.
local bindings = require '@lunette-contracts/bindings'

local specs = {}

-- `moving` is whether the mouse moves something that snaps.
function specs.list(moving: () -> boolean): { bindings.Spec }
  return {
    {
      name = 'increment',
      offered = moving,
      title = 'Move in fixed steps',
      description = 'Rounds movement, rotation, and scale to fixed steps in place of alignment snapping while held.',
      context = 'session',
      subject = 'panel',
      keyboardMouse = {
        label = 'Hold Ctrl during a mouse drag',
        inputs = { { kind = 'key', controls = { 'lctrl', 'rctrl' }, gestures = { 'hold' } } },
      },
      controllers = {
        label = "Hold either hand's upper face button during a controller grab",
        inputs = { { kind = 'controller', controls = { 'upper-face' }, gestures = { 'hold' } } },
      },
    },
    {
      name = 'suspend',
      offered = moving,
      title = 'Turn snapping off',
      description = 'Suspends alignment snapping while held, as the precision modifier does.',
      context = 'session',
      subject = 'panel',
      keyboardMouse = {
        label = 'Hold Alt during a mouse drag',
        inputs = { { kind = 'key', controls = { 'lalt', 'ralt' }, gestures = { 'hold' } } },
      },
    },
  }
end

return specs
