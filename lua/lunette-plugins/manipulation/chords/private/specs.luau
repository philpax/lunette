-- The bindings that the keyboard chords register. The bindings service executes the chords that start a keyboard
-- manipulation and the nudges; the session executes the keys it receives through key routing, which are registered in
-- the keyboard manipulation context for inspection and conflict checking. docs/users/bindings/desktop/chords.md lists them.
local bindings = require '@lunette-contracts/bindings'
local modal = require './modal'

local specs = {}

-- A nudge's direction in the target's own axes: right, up, or towards its front, which faces the viewer.
export type Nudge = 'left' | 'right' | 'up' | 'down' | 'nearer' | 'farther'

-- What the broker runs for the chords it executes. A nudge names the key that pressed it, whose release ends its burst.
export type Runs = {
  read start: (modal.Mode) -> (),
  read nudge: (Nudge, KeyCode) -> (),
}

local NUDGE_KEYS: { [KeyCode]: Nudge } = {
  left = 'left',
  right = 'right',
  up = 'up',
  down = 'down',
  pageup = 'farther',
  pagedown = 'nearer',
}

-- The keys whose presses `nudge` maps to a direction.
function specs.nudgeOf(key: KeyCode): Nudge?
  return NUDGE_KEYS[key]
end

local function chord(key: KeyCode): { bindings.Input }
  return { { kind = 'key', controls = { key }, modifiers = { 'lunette' } } }
end

-- The specs in registration order.
function specs.list(runs: Runs): { bindings.Spec }
  local function starts(mode: modal.Mode): (bindings.Press) -> ()
    return function(_press: bindings.Press): ()
      runs.start(mode)
    end
  end
  local function nudges(press: bindings.Press): ()
    local direction = specs.nudgeOf(press.key)
    if direction then
      runs.nudge(direction, press.key)
    end
  end
  return {
    {
      name = 'move',
      title = 'Move',
      description = 'Starts a keyboard move of the selected panel, or of the panel under the cursor when nothing is '
        .. 'selected.',
      context = 'always',
      subject = 'panel',
      keyboardMouse = { label = 'Super+G', inputs = chord 'g' },
      run = starts 'move',
    },
    {
      name = 'rotate',
      title = 'Rotate',
      description = 'Starts a keyboard rotation of the selected panel, or of the panel under the cursor when nothing '
        .. 'is selected.',
      context = 'always',
      subject = 'panel',
      keyboardMouse = { label = 'Super+R', inputs = chord 'r' },
      run = starts 'rotate',
    },
    {
      name = 'scale',
      title = 'Scale',
      description = 'Starts a keyboard scale of the selected panel, or of the panel under the cursor when nothing is '
        .. 'selected.',
      context = 'always',
      subject = 'panel',
      keyboardMouse = { label = 'Super+S', inputs = chord 's' },
      run = starts 'scale',
    },
    {
      name = 'axis',
      title = 'Lock to an axis',
      description = "Constrains the manipulation to an axis; pressing the same key again switches from the panel's "
        .. "axes to the workspace frame's axes, and a third press clears the constraint.",
      context = 'keyboard-manipulation',
      subject = 'panel',
      keyboardMouse = { label = 'X, Y, or Z', inputs = { { kind = 'key', controls = { 'x', 'y', 'z' } } } },
    },
    {
      name = 'plane',
      title = 'Lock to a plane',
      description = 'Constrains the manipulation to the plane that excludes an axis; pressing the same keys again '
        .. "switches from the panel's axes to the workspace frame's axes, and a third press clears the constraint.",
      context = 'keyboard-manipulation',
      subject = 'panel',
      keyboardMouse = {
        label = 'Shift+X, Shift+Y, or Shift+Z',
        inputs = { { kind = 'key', controls = { 'x', 'y', 'z' }, modifiers = { 'shift' } } },
      },
    },
    {
      name = 'cycle-axis',
      title = 'Next axis',
      description = 'Constrains the manipulation to the next axis in turn: X, Y, Z, then none.',
      context = 'keyboard-manipulation',
      subject = 'panel',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'tab' } } } },
    },
    {
      name = 'value',
      title = 'Type an exact amount',
      description = 'Types an exact value from the digits, decimal mark, and minus that the keyboard layout types.',
      context = 'keyboard-manipulation',
      subject = 'panel',
      keyboardMouse = {
        label = 'Digits, period, and minus',
        inputs = { { kind = 'key', controls = modal.CHARACTER_KEYS } },
      },
    },
    {
      name = 'erase',
      title = 'Erase a digit',
      description = 'Erases the last character of a typed value.',
      context = 'keyboard-manipulation',
      subject = 'panel',
      keyboardMouse = { label = 'Backspace', inputs = { { kind = 'key', controls = { 'backspace' } } } },
    },
    {
      name = 'commit',
      title = 'Keep',
      description = 'Commits the manipulation.',
      context = 'keyboard-manipulation',
      subject = 'panel',
      keyboardMouse = {
        label = 'Enter or primary button',
        inputs = {
          { kind = 'key', controls = { 'return', 'kpenter' } },
          { kind = 'mouse', controls = { 'primary' } },
        },
      },
    },
    {
      name = 'cancel',
      title = 'Cancel',
      description = 'Cancels the manipulation and returns the panel to where it started.',
      context = 'keyboard-manipulation',
      subject = 'panel',
      keyboardMouse = {
        label = 'Secondary button',
        inputs = { { kind = 'mouse', controls = { 'secondary' } } },
      },
    },
    {
      name = 'nudge',
      title = 'Nudge the selection',
      description = 'Moves the selected panel by one increment within its plane.',
      context = 'selection',
      subject = 'panel',
      keyboardMouse = {
        label = 'Super+Left, Super+Right, Super+Up, or Super+Down',
        inputs = {
          { kind = 'key', controls = { 'left', 'right', 'up', 'down' }, modifiers = { 'lunette' } },
        },
      },
      -- A held nudge follows the host's key repeat; the start chords and the session's keys act once.
      repeats = true,
      run = nudges,
    },
    {
      name = 'nudge-depth',
      title = 'Nudge selection in depth',
      description = 'Moves the selected panel by one increment in depth.',
      context = 'selection',
      subject = 'panel',
      keyboardMouse = {
        label = 'Super+Page Up or Super+Page Down',
        inputs = { { kind = 'key', controls = { 'pageup', 'pagedown' }, modifiers = { 'lunette' } } },
      },
      repeats = true,
      run = nudges,
    },
  }
end

return specs
