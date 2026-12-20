-- The mouse pointer's bindings. They are registered at activation, before any mouse input, so the bindings exist
-- without a mouse. The interaction service delivers presses and the wheel to the content under the cursor, the broker
-- runs the recenter and mirror passthrough chords, and the plugin acts on the rest itself.
local bindings = require '@lunette-contracts/bindings'

local specs = {}

export type Runs = {
  read recenter: (bindings.Press) -> (),
  read startPassthrough: (bindings.Press) -> (),
}

-- The chord that starts mirror passthrough over a monitor mirror and ends it again.
specs.PASSTHROUGH_KEY = 'escape' :: KeyCode
specs.PASSTHROUGH_INPUT = table.freeze {
  kind = 'key',
  controls = table.freeze { specs.PASSTHROUGH_KEY },
  modifiers = table.freeze { 'lunette', 'shift' },
} :: bindings.KeyInput

function specs.list(runs: Runs): { bindings.Spec }
  return {
    {
      name = 'press',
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
      description = 'Scrolls the content under the cursor.',
      context = 'always',
      keyboardMouse = {
        label = 'Wheel on content',
        inputs = { { kind = 'mouse', controls = { 'wheel' }, surfaces = { 'content' } } },
      },
    },
    {
      name = 'clear-focus',
      description = 'Ends the keyboard focus that a mouse click gave a window.',
      context = 'always',
      keyboardMouse = {
        label = 'Primary click on empty space',
        inputs = { { kind = 'mouse', controls = { 'primary' }, surfaces = { 'empty' } } },
      },
    },
    {
      name = 'recenter',
      description = 'Moves the cursor to the direction the head faces.',
      context = 'always',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'home' }, modifiers = { 'lunette' } } } },
      run = runs.recenter,
    },
    {
      name = 'mirror-passthrough',
      description = 'Starts mirror passthrough: hides the cursor and sends raw relative mouse motion and every key to the '
        .. 'host desktop.',
      context = 'always',
      keyboardMouse = { label = 'Super+Shift+Escape over a monitor mirror', inputs = { specs.PASSTHROUGH_INPUT } },
      run = runs.startPassthrough,
    },
    -- Mirror passthrough takes every key before the broker, so the plugin matches this chord itself.
    {
      name = 'end-mirror-passthrough',
      description = 'Ends mirror passthrough and shows the cursor where passthrough started. Reserved within mirror '
        .. 'passthrough.',
      context = 'mirror-passthrough',
      keyboardMouse = { inputs = { specs.PASSTHROUGH_INPUT } },
    },
    -- A session that the mouse drives holds key routing, so the modifier reaches the session rather than the broker,
    -- and the plugin reads it from the frame's key state.
    {
      name = 'precision',
      description = "Reduces the cursor's gain during any manipulation that the mouse drives, while held.",
      context = 'session',
      keyboardMouse = {
        label = 'Hold Shift',
        inputs = { { kind = 'key', controls = { 'lshift', 'rshift' }, gestures = { 'hold' } } },
      },
    },
    -- The plugin that carries a drag payload holds the payload context, and the wheel then moves the cursor.
    {
      name = 'depth',
      description = 'Moves the cursor, and the drag payload it carries, nearer or farther.',
      context = 'payload',
      keyboardMouse = { inputs = { { kind = 'mouse', controls = { 'wheel' } } } },
    },
  }
end

return specs
