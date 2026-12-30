-- The key chords that the switcher acts on. docs/users/bindings/desktop/workspace-cube.md is generated from them. A press
-- or a scroll on a tile is a press of a visible control, so the switcher registers no binding for it.
local bindings = require '@lunette-contracts/bindings'

local specs = {}

function specs.list(toggle: () -> ()): { bindings.Spec }
  return {
    {
      name = 'toggle',
      title = 'Open the workspace cube',
      description = 'Opens the cube switcher in front of the user, or closes it without a change.',
      context = 'always',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'o' }, modifiers = { 'lunette' } } } },
      run = function(_press: bindings.Press): ()
        toggle()
      end,
    },
    -- The open switcher holds key routing, so it receives these keys itself.
    {
      name = 'step',
      title = 'Move the cube cursor',
      description = 'Moves the cursor of the open cube switcher one tile. Page Up moves it farther away, and Page Down '
        .. 'nearer.',
      context = 'key-routing',
      keyboardMouse = {
        label = 'Arrow keys, Page Up, or Page Down',
        inputs = {
          { kind = 'key', controls = { 'left', 'right', 'up', 'down', 'pageup', 'pagedown' } },
        },
      },
    },
    {
      name = 'choose',
      title = 'Choose the tile at the cube cursor',
      description = 'Switches to the workspace at the cursor of the open cube switcher, or creates one in an empty tile.',
      context = 'key-routing',
      keyboardMouse = {
        label = 'Enter or keypad Enter',
        inputs = { { kind = 'key', controls = { 'return', 'kpenter' } } },
      },
    },
  }
end

return specs
