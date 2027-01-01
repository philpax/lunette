-- The bindings that direct grab acts on, by input method. docs/users/bindings/desktop/grab.md is generated from them.
local bindings = require '@lunette-contracts/bindings'

local PANEL: { bindings.SurfaceClass } = { 'content', 'titlebar', 'frame-edge', 'handle' }
local DRAG: { bindings.SurfaceClass } = { 'content', 'titlebar', 'frame-edge', 'handle', 'empty' }

local specs: { bindings.Spec } = {
  {
    name = 'grab',
    title = 'Move',
    description = 'Carries a panel or its selection. A mouse drag over empty space carries the selection or every movable panel.',
    context = 'always',
    subject = 'panel',
    keyboardMouse = {
      label = 'Super+primary drag',
      inputs = {
        {
          kind = 'mouse',
          controls = { 'primary' },
          gestures = { 'drag' },
          modifiers = { 'lunette' },
          surfaces = DRAG,
        },
        {
          kind = 'mouse',
          controls = { 'primary' },
          gestures = { 'drag' },
          modifiers = { 'lunette', 'shift' },
          surfaces = DRAG,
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
    title = 'Move',
    description = 'Grabs a panel by its titlebar and carries it with the interactor.',
    context = 'always',
    subject = 'panel',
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
    title = 'Nearer or farther',
    description = 'Moves the panel under the cursor nearer or farther without grabbing it.',
    context = 'always',
    subject = 'panel',
    keyboardMouse = {
      label = 'Super+wheel over a panel',
      inputs = { { kind = 'mouse', controls = { 'wheel' }, modifiers = { 'lunette' }, surfaces = PANEL } },
    },
  },
  {
    name = 'rotate',
    title = 'Rotate',
    description = 'Rotates a panel or its selection. Over empty space without a selection, rotates every movable panel about the head.',
    context = 'always',
    subject = 'panel',
    keyboardMouse = {
      label = 'Super+secondary drag',
      inputs = {
        {
          kind = 'mouse',
          controls = { 'secondary' },
          gestures = { 'drag' },
          modifiers = { 'lunette' },
          surfaces = DRAG,
        },
      },
    },
  },
  {
    name = 'scale',
    title = 'Scale',
    description = 'Scales the panel under the cursor.',
    context = 'always',
    subject = 'panel',
    keyboardMouse = {
      label = 'Super+Shift+wheel over a panel',
      inputs = {
        { kind = 'mouse', controls = { 'wheel' }, modifiers = { 'lunette', 'shift' }, surfaces = PANEL },
      },
    },
  },
  {
    name = 'depth-axis',
    title = 'Nearer or farther',
    description = 'Moves the held panel nearer or farther along the ray, faster when it is farther away.',
    context = 'grab',
    subject = 'panel',
    keyboardMouse = { label = 'Wheel', inputs = { { kind = 'mouse', controls = { 'wheel' } } } },
    controllers = {
      label = 'Thumbstick up and down',
      inputs = {
        { kind = 'controller', controls = { 'thumbstick-up', 'thumbstick-down' }, gestures = { 'hold' } },
      },
    },
  },
  {
    name = 'turn',
    title = 'Rotate in place',
    description = 'Turns the held panel with the mouse while it stays where it is.',
    context = 'grab',
    subject = 'panel',
    keyboardMouse = {
      label = 'Hold E',
      inputs = { { kind = 'key', controls = { 'e' }, gestures = { 'hold' } } },
    },
  },
  {
    name = 'turn-snap',
    title = 'Rotate to even angles',
    description = 'Rounds the angles of a rotation in place to fixed steps in the workspace frame.',
    context = 'grab',
    subject = 'panel',
    keyboardMouse = {
      label = 'Hold E and Shift',
      inputs = { { kind = 'key', controls = { 'e' }, modifiers = { 'shift' }, gestures = { 'hold' } } },
    },
  },
  {
    name = 'face',
    title = 'Face the user',
    description = 'Turns the held panel to face the user.',
    context = 'grab',
    subject = 'panel',
    keyboardMouse = { inputs = { { kind = 'key', controls = { 'f' } } } },
  },
  {
    name = 'rigid-follow',
    title = 'Turn freely with the hand',
    description = "Makes the held panel follow the controller's full pose while held.",
    context = 'grab',
    subject = 'panel',
    controllers = {
      label = 'Hold the trigger during a grip grab',
      inputs = { { kind = 'controller', controls = { 'trigger' }, gestures = { 'hold' } } },
    },
  },
  {
    name = 'two-handed-scale',
    title = 'Scale',
    description = 'Scales the held panel by the change in distance between two interactors; with two hands, also turns '
      .. "it about the workspace frame's up by the rotation of the line between them.",
    context = 'grab',
    subject = 'panel',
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
    title = 'Cancel',
    description = 'Cancels a grab and returns the panel to where it was.',
    context = 'session',
    subject = 'panel',
    controllers = {
      label = 'Double-tap the upper face button of a hand that holds the panel',
      inputs = { { kind = 'controller', controls = { 'upper-face' }, gestures = { 'double-tap' } } },
    },
  },
  {
    name = 'yaw-axis',
    title = 'Turn',
    description = "Turns the held panel about the workspace frame's up.",
    context = 'grab',
    subject = 'panel',
    controllers = {
      label = 'Thumbstick left and right',
      inputs = {
        { kind = 'controller', controls = { 'thumbstick-left', 'thumbstick-right' }, gestures = { 'hold' } },
      },
    },
  },
}

return specs
