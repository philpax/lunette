-- The mouse pointer's bindings. They are registered at activation, before any mouse input, so the bindings exist
-- without a mouse. The interaction service delivers presses and the wheel to the content under the cursor, the broker
-- runs the recenter and relative mouse mode chords, and the plugin acts on the rest itself.
local bindings = require '@lunette-contracts/bindings'

local specs = {}

export type Runs = {
  read recenter: (bindings.Press) -> (),
  read find: (bindings.Press) -> (),
  read startRelative: (bindings.Press) -> (),
  -- Whether the cursor is on a monitor mirror, and whether the mouse drives a manipulation.
  read onMirror: () -> boolean,
  read driving: () -> boolean,
}

function specs.list(runs: Runs): { bindings.Spec }
  return {
    {
      name = 'press',
      title = 'Click',
      description = 'Presses the left, right, or middle button on the content under the cursor.',
      context = 'always',
      keyboardMouse = {
        label = 'Primary, secondary, or middle button on content',
        inputs = {
          {
            kind = 'mouse',
            controls = { 'primary', 'secondary', 'middle' },
            gestures = { 'tap', 'drag' },
            surfaces = { 'content' },
          },
        },
      },
    },
    {
      name = 'scroll',
      title = 'Scroll',
      description = 'Scrolls the content under the cursor.',
      context = 'always',
      keyboardMouse = {
        label = 'Wheel on content',
        inputs = { { kind = 'mouse', controls = { 'wheel' }, surfaces = { 'content' } } },
      },
    },
    {
      name = 'recenter',
      title = 'Bring the cursor back',
      description = 'Moves the cursor to the direction the head faces.',
      context = 'always',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'home' }, modifiers = { 'lunette' } } } },
      run = runs.recenter,
    },
    {
      name = 'find',
      title = 'Find the cursor',
      description = 'Shows where the cursor is: rings close in on it, and a trail leads to it from where the user looks.',
      context = 'always',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'f' }, modifiers = { 'lunette' } } } },
      run = runs.find,
    },
    {
      name = 'relative-mode',
      title = 'Lock mouse to a mirror',
      description = 'Starts relative mouse mode over the monitor mirror under the cursor: hides the cursor and sends '
        .. 'relative mouse motion, the buttons, the wheel, and every key to the host desktop until the leader ends it.',
      context = 'always',
      keyboardMouse = {
        label = 'Super+P over a monitor mirror',
        inputs = { { kind = 'key', controls = { 'p' }, modifiers = { 'lunette' } } },
      },
      run = runs.startRelative,
      offered = runs.onMirror,
    },
    -- A session that the mouse drives holds key routing, so the modifier reaches the session rather than the broker,
    -- and the plugin reads it from the frame's key state.
    {
      name = 'precision',
      offered = runs.driving,
      title = 'Slow down',
      description = "Reduces the cursor's gain during any manipulation that the mouse drives, while held.",
      context = 'session',
      keyboardMouse = {
        label = 'Hold Shift',
        inputs = { { kind = 'key', controls = { 'lshift', 'rshift' }, gestures = { 'hold' } } },
      },
    },
    {
      name = 'reach',
      title = 'Cursor nearer or farther',
      description = 'Moves the cursor nearer or farther while it points at empty space. It takes the depth of a panel '
        .. 'that it then points at.',
      context = 'always',
      keyboardMouse = {
        label = 'Wheel over empty space',
        inputs = { { kind = 'mouse', controls = { 'wheel' }, surfaces = { 'empty' } } },
      },
    },
    -- The plugin that carries a drag payload holds the payload context, and the wheel then moves the cursor.
    {
      name = 'depth',
      title = 'Nearer or farther',
      description = 'Moves the cursor, and the drag payload it carries, nearer or farther.',
      context = 'payload',
      keyboardMouse = { inputs = { { kind = 'mouse', controls = { 'wheel' } } } },
    },
  }
end

return specs
