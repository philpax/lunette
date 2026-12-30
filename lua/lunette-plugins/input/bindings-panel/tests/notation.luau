-- Covers the short form of mouse and keyboard inputs.
local testing = require '@testing'
local expect = testing.expect
local bindings = require '@lunette-contracts/bindings'
local notation = require '../private/notation'

local test = testing.suite()

local function key(controls: { KeyCode }, modifiers: { bindings.Modifier }?): bindings.Input
  return { kind = 'key', controls = controls, modifiers = modifiers }
end

local function mouse(
  control: bindings.MouseControl,
  gesture: bindings.Gesture,
  modifiers: { bindings.Modifier }?,
  surfaces: { bindings.SurfaceClass }?
): bindings.Input
  return { kind = 'mouse', controls = { control }, gestures = { gesture }, modifiers = modifiers, surfaces = surfaces }
end

local CASES: { { read wanted: string, read inputs: { bindings.Input } } } = {
  { wanted = 'Super+G', inputs = { key({ 'g' }, { 'lunette' }) } },
  { wanted = 'Super+Shift+Z', inputs = { key({ 'z' }, { 'shift', 'logo' }) } },
  { wanted = 'Super+Arrows', inputs = { key({ 'down', 'left', 'right', 'up' }, { 'lunette' }) } },
  { wanted = 'Arrows WASD', inputs = { key { 'left', 'right', 'up', 'down', 'a', 'd', 'w', 's' } } },
  { wanted = 'Left Right', inputs = { key { 'left', 'right' } } },
  { wanted = 'Super+PgUp/Dn', inputs = { key({ 'pagedown', 'pageup' }, { 'lunette' }) } },
  {
    wanted = 'Super+Ctrl+1-9',
    inputs = { key({ '1', '2', '3', '4', '5', '6', '7', '8', '9' }, { 'lunette', 'control' }) },
  },
  { wanted = 'X Y Z', inputs = { key { 'x', 'y', 'z' } } },
  { wanted = 'Shift', inputs = { key { 'lshift', 'rshift' } } },
  {
    wanted = '0-9 - .',
    inputs = {
      key { '-', '.', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'kp-', 'kp.', 'kp0', 'kp5' },
    },
  },
  { wanted = 'Enter or Click', inputs = { key { 'kpenter', 'return' }, mouse('primary', 'tap') } },
  { wanted = 'Drag titlebar', inputs = { mouse('primary', 'drag', nil, { 'titlebar' }) } },
  { wanted = 'Right click titlebar', inputs = { mouse('secondary', 'tap', nil, { 'titlebar' }) } },
  { wanted = 'Click empty space', inputs = { mouse('primary', 'tap', nil, { 'empty' }) } },
  { wanted = 'Super+wheel in space', inputs = { mouse('wheel', 'tap', { 'lunette' }, { 'empty' }) } },
  { wanted = 'Super+right drag', inputs = { mouse('secondary', 'drag', { 'lunette' }, { 'content', 'titlebar' }) } },
  { wanted = 'Super+Shift+wheel', inputs = { mouse('wheel', 'tap', { 'lunette', 'shift' }) } },
  { wanted = 'Any button', inputs = { { kind = 'mouse', controls = { 'primary', 'secondary', 'middle' } } } },
}

test('each input reads in a few characters', function()
  for _, case in CASES do
    expect.equal(notation.of({ label = 'unused', inputs = case.inputs }, 'logo'), case.wanted, case.wanted)
  end
end)

test('each of several inputs reads on its own, with those that read alike', function()
  local described = { label = '', inputs = { key { 'return' }, mouse('primary', 'tap'), key { 'return' } } }
  local texts = {}
  for index, named in notation.list(described, 'logo') do
    texts[index] = `{named.text} {#named.inputs}`
  end
  expect.equal(table.concat(texts, ', '), 'Enter 2, Click 1')
end)

test('the lunette modifier reads as the key that the configuration chose', function()
  expect.equal(notation.of({ label = '', inputs = { key({ 'g' }, { 'lunette' }) } }, 'alt'), 'Alt+G')
end)

return test
