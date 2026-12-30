-- The key chords that the switcher acts on. docs/users/bindings/desktop/workspace-cube.md is generated from them. A press
-- or a scroll on a tile is a press of a visible control, so the switcher registers no binding for it.
local bindings = require '@lunette-contracts/bindings'

local specs = {}

-- `open` is whether the switcher is open.
function specs.list(toggle: () -> (), open: () -> boolean): { bindings.Spec }
  return {
    {
      name = 'toggle',
      title = 'Workspace cube',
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
      offered = open,
      title = 'Move the cube cursor',
      description = 'Moves the cursor of the open cube switcher one tile. W, A, S, and D move it as the arrow keys do. '
        .. 'Page Up moves it farther away, and Page Down nearer.',
      context = 'key-routing',
      keyboardMouse = {
        label = 'Arrow keys, WASD, Page Up, or Page Down',
        inputs = {
          { kind = 'key', controls = { 'left', 'right', 'up', 'down', 'a', 'd', 'w', 's', 'pageup', 'pagedown' } },
        },
      },
    },
    {
      name = 'choose',
      offered = open,
      title = 'Choose the tile',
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
