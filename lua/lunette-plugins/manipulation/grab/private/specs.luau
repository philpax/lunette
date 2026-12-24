-- The bindings that direct grab acts on, by input method. docs/users/bindings/desktop/grab.md is generated from them.
local bindings = require '@lunette-contracts/bindings'

local PANEL: { bindings.SurfaceClass } = { 'content', 'titlebar', 'frame-edge', 'handle' }

local specs: { bindings.Spec } = {
  {
    name = 'grab',
    description = 'Grabs a grabbable surface and carries it with the interactor.',
    context = 'always',
    keyboardMouse = {
      label = 'Super+primary drag anywhere on a panel',
      inputs = {
        {
          kind = 'mouse',
          controls = { 'primary' },
          gestures = { 'drag' },
          modifiers = { 'lunette' },
          surfaces = PANEL,
        },
      },
    },
    controllers = {
      label = 'Grip on a grabbable surface',
      inputs = { { kind = 'controller', controls = { 'grip' }, gestures = { 'hold' }, surfaces = PANEL } },
    },
  },
  {
    name = 'titlebar-grab',
    description = 'Grabs a panel by its titlebar and carries it with the interactor.',
    context = 'always',
    keyboardMouse = {
      label = 'Primary drag on a titlebar outside its buttons',
      inputs = { { kind = 'mouse', controls = { 'primary' }, gestures = { 'drag' }, surfaces = { 'titlebar' } } },
    },
    controllers = {
      label = 'Trigger on a titlebar outside its buttons',
      inputs = {
        { kind = 'controller', controls = { 'trigger' }, gestures = { 'drag' }, surfaces = { 'titlebar' } },
      },
    },
    hands = {
      label = 'Pinch on a titlebar outside its buttons',
      inputs = { { kind = 'hand', controls = { 'pinch' }, gestures = { 'drag' }, surfaces = { 'titlebar' } } },
    },
  },
  {
    name = 'depth',
    description = 'Moves the panel under the cursor nearer or farther without grabbing it.',
    context = 'always',
    keyboardMouse = {
      label = 'Super+wheel over a panel',
      inputs = { { kind = 'mouse', controls = { 'wheel' }, modifiers = { 'lunette' }, surfaces = PANEL } },
    },
  },
  {
    name = 'rotate',
    description = "Rotates the panel under the cursor: horizontal motion turns it about the workspace frame's up, and "
      .. 'vertical motion pitches it.',
    context = 'always',
    keyboardMouse = {
      label = 'Super+secondary drag over a panel',
      inputs = {
        {
          kind = 'mouse',
          controls = { 'secondary' },
          gestures = { 'drag' },
          modifiers = { 'lunette' },
          surfaces = PANEL,
        },
      },
    },
  },
  {
    name = 'scale',
    description = 'Scales the panel under the cursor.',
    context = 'always',
    keyboardMouse = {
      label = 'Super+Shift+wheel over a panel',
      inputs = {
        { kind = 'mouse', controls = { 'wheel' }, modifiers = { 'lunette', 'shift' }, surfaces = PANEL },
      },
    },
  },
  {
    name = 'depth-axis',
    description = 'Moves the held panel nearer or farther along the ray, faster when it is farther away.',
    context = 'grab',
    keyboardMouse = { label = 'Wheel', inputs = { { kind = 'mouse', controls = { 'wheel' } } } },
    controllers = {
      label = 'Thumbstick up and down',
      inputs = {
        { kind = 'controller', controls = { 'thumbstick-up', 'thumbstick-down' }, gestures = { 'hold' } },
      },
    },
  },
  {
    name = 'rigid-follow',
    description = "Makes the held panel follow the controller's full pose while held.",
    context = 'grab',
    controllers = {
      label = 'Hold the trigger during a grip grab',
      inputs = { { kind = 'controller', controls = { 'trigger' }, gestures = { 'hold' } } },
    },
  },
  {
    name = 'two-handed-scale',
    description = 'Scales the held panel by the change in distance between two interactors; with two hands, also turns '
      .. "it about the workspace frame's up by the rotation of the line between them.",
    context = 'grab',
    controllers = {
      label = 'Grip the same panel with the other controller',
      inputs = { { kind = 'controller', controls = { 'grip' }, gestures = { 'hold' }, surfaces = PANEL } },
    },
    hands = {
      label = 'Pinch the same panel with both hands',
      inputs = { { kind = 'hand', controls = { 'pinch' }, gestures = { 'hold' }, surfaces = PANEL } },
    },
  },
  -- The binding shares the session context with the increment hold of the same button, because a binding of the more
  -- specific session context would shadow it in the grab context.
  {
    name = 'cancel',
    description = 'Cancels a grab and returns the panel to where it was.',
    context = 'session',
    controllers = {
      label = 'Double-tap the upper face button of a hand that holds the panel',
      inputs = { { kind = 'controller', controls = { 'upper-face' }, gestures = { 'double-tap' } } },
    },
  },
  {
    name = 'yaw-axis',
    description = "Turns the held panel about the workspace frame's up.",
    context = 'grab',
    controllers = {
      label = 'Thumbstick left and right',
      inputs = {
        { kind = 'controller', controls = { 'thumbstick-left', 'thumbstick-right' }, gestures = { 'hold' } },
      },
    },
  },
}

return specs
