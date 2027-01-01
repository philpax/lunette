-- Covers the bindings that the shipped desktop registers at activation, before any input device is used.
local testing = require '@testing'
local expect = testing.expect
local desktop = require '@lunette-desktop'
local bindings = require '@lunette-contracts/bindings'

local test = testing.suite()

-- The labels of the shipped defaults, by binding id: mouse and keyboard, controllers, and hands.
local LABELS: { [string]: { string } } = {
  ['bindings.modifier'] = { 'Super', 'None', 'None' },
  ['bindings.leader'] = { 'Super+Space', 'None', 'None' },
  ['desktop/actions.hide-panels'] = { 'None', "Double-tap the left hand's upper face button", 'None' },
  ['desktop/bindings.toggle'] = { 'Super+/', 'None', 'None' },
  ['desktop/chords.axis'] = { 'X, Y, or Z', 'None', 'None' },
  ['desktop/chords.cancel'] = { 'Secondary button', 'None', 'None' },
  ['desktop/chords.commit'] = { 'Enter or primary button', 'None', 'None' },
  ['desktop/chords.cycle-axis'] = { 'Tab', 'None', 'None' },
  ['desktop/chords.erase'] = { 'Backspace', 'None', 'None' },
  ['desktop/chords.move'] = { 'Super+G', 'None', 'None' },
  ['desktop/chords.nudge'] = { 'Super+Left, Super+Right, Super+Up, or Super+Down', 'None', 'None' },
  ['desktop/chords.nudge-depth'] = { 'Super+Page Up or Super+Page Down', 'None', 'None' },
  ['desktop/chords.plane'] = { 'Shift+X, Shift+Y, or Shift+Z', 'None', 'None' },
  ['desktop/chords.rotate'] = { 'Super+R', 'None', 'None' },
  ['desktop/chords.scale'] = { 'Super+S', 'None', 'None' },
  ['desktop/chords.value'] = { 'Digits, period, and minus', 'None', 'None' },
  ['desktop/decorations.close'] = { 'Super+Q over a panel', 'None', 'None' },
  ['desktop/decorations.context-menu'] = { 'Secondary button on a titlebar', 'None', 'None' },
  ['desktop/grab.depth'] = { 'Super+wheel over a panel', 'None', 'None' },
  ['desktop/grab.depth-axis'] = { 'Wheel', 'Thumbstick up and down', 'None' },
  ['desktop/grab.face'] = { 'F', 'None', 'None' },
  ['desktop/grab.grab'] = { 'Super+primary drag', 'Grip on a grabbable surface', 'None' },
  ['desktop/grab.rigid-follow'] = { 'None', 'Hold the trigger during a grip grab', 'None' },
  ['desktop/grab.rotate'] = { 'Super+secondary drag', 'None', 'None' },
  ['desktop/grab.scale'] = { 'Super+Shift+wheel over a panel', 'None', 'None' },
  ['desktop/grab.titlebar-grab'] = {
    'Primary drag on a titlebar outside its buttons',
    'Trigger on a titlebar outside its buttons',
    'Pinch on a titlebar outside its buttons',
  },
  ['desktop/grab.turn'] = { 'Hold E', 'None', 'None' },
  ['desktop/grab.turn-snap'] = { 'Hold E and Shift', 'None', 'None' },
  ['desktop/grab.two-handed-scale'] = {
    'None',
    'Grip the same panel with the other controller',
    'Pinch the same panel with both hands',
  },
  ['desktop/grab.yaw-axis'] = { 'None', 'Thumbstick left and right', 'None' },
  ['desktop/handles.density'] = { 'Shift+drag the dot', 'None', 'None' },
  ['desktop/handles.scale'] = { 'Drag the corner dot', 'None', 'None' },
  ['desktop/launcher.open'] = { 'Super+D', 'None', 'None' },
  ['desktop/launcher.terminal'] = { 'Super+Enter', 'None', 'None' },
  ['desktop/menu.summon'] = { 'Super+M', 'None', 'None' },
  ['desktop/menu.open-at-cursor'] = { 'Secondary click on empty space', 'None', 'None' },
  ['desktop/keyboard-focus.clear-focus'] = { 'Primary click on empty space', 'None', 'None' },
  ['desktop/mouse-pointer.depth'] = { 'Wheel', 'None', 'None' },
  ['desktop/mouse-pointer.find'] = { 'Super+F', 'None', 'None' },
  ['desktop/mouse-pointer.precision'] = { 'Hold Shift', 'None', 'None' },
  ['desktop/mouse-pointer.press'] = { 'Primary, secondary, or middle button on content', 'None', 'None' },
  ['desktop/mouse-pointer.reach'] = { 'Wheel over empty space', 'None', 'None' },
  ['desktop/mouse-pointer.recenter'] = { 'Super+Home', 'None', 'None' },
  ['desktop/mouse-pointer.relative-mode'] = { 'Super+P over a monitor mirror', 'None', 'None' },
  ['desktop/mouse-pointer.scroll'] = { 'Wheel on content', 'None', 'None' },
  ['desktop/simulator.descend'] = { 'E, with no modifier held other than Shift or Ctrl', 'None', 'None' },
  ['desktop/simulator.faster'] = { 'Hold Shift', 'None', 'None' },
  ['desktop/simulator.look'] = {
    'Secondary drag in the desktop window while the cursor points at no surface',
    'None',
    'None',
  },
  ['desktop/simulator.move'] = {
    'W, A, S, and D, or the arrow keys, with no modifier held other than Shift or Ctrl',
    'None',
    'None',
  },
  ['desktop/simulator.rise'] = { 'Q, with no modifier held other than Shift or Ctrl', 'None', 'None' },
  ['desktop/simulator.slower'] = { 'Hold Ctrl', 'None', 'None' },
  ['desktop/grab.cancel'] = {
    'None',
    'Double-tap the upper face button of a hand that holds the panel',
    'None',
  },
  ['desktop/snapping.increment'] = {
    'Hold Ctrl during a mouse drag',
    "Hold either hand's upper face button during a controller grab",
    'None',
  },
  ['desktop/snapping.suspend'] = { 'Hold Alt during a mouse drag', 'None', 'None' },
  ['desktop/workspace-cube.choose'] = { 'Enter or keypad Enter', 'None', 'None' },
  ['desktop/workspace-cube.send'] = { 'Super+Ctrl+O', 'None', 'None' },
  ['desktop/workspace-cube.step'] = { 'Arrow keys, WASD, Page Up, or Page Down', 'None', 'None' },
  ['desktop/workspace-cube.toggle'] = { 'Super+O', 'None', 'None' },
  ['desktop/workspace-menu.carry-adjacent'] = { 'Super+Page Up or Super+Page Down', 'None', 'None' },
  ['desktop/workspace-menu.carry-by-position'] = { 'Super+1 to Super+9', 'None', 'None' },
  ['desktop/workspace-menu.name'] = { 'Super+N', 'None', 'None' },
  ['desktop/workspace-menu.reorder'] = { 'Super+Shift+Page Up or Super+Shift+Page Down', 'None', 'None' },
  ['desktop/workspace-menu.send-adjacent'] = { 'Super+Ctrl+Page Up or Super+Ctrl+Page Down', 'None', 'None' },
  ['desktop/workspace-menu.send-by-position'] = { 'Super+Ctrl+1 to Super+Ctrl+9', 'None', 'None' },
  ['desktop/workspace-menu.switch-adjacent'] = { 'Super+Page Up or Super+Page Down', 'None', 'None' },
  ['desktop/workspace-menu.switch-by-position'] = { 'Super+1 to Super+9', 'None', 'None' },
  ['desktop/workspace-menu.switch-wheel'] = { 'Super+wheel over empty space', 'None', 'None' },
  ['history.redo'] = { 'Super+Shift+Z', 'None', 'None' },
  ['history.undo'] = { 'Super+Z', 'None', 'None' },
  ['selection.adjust'] = { 'Super+E', 'None', 'None' },
  ['selection.all'] = { 'Super+A', 'None', 'None' },
  ['selection.mode-press'] = { 'Primary click', 'Trigger on a panel', 'Pinch on a panel' },
  ['selection.none'] = { 'Super+Shift+A', 'None', 'None' },
  ['selection.select-panel'] = { 'Super+primary button', 'None', 'None' },
  ['selection.toggle-panel'] = { 'Super+Shift+primary button', 'None', 'None' },
  ['interaction.cancel'] = { 'Escape', 'None', 'None' },
  ['laser.precision'] = { 'None', "Hold either hand's lower face button", 'None' },
  ['laser.press'] = { 'None', 'Trigger on content', 'Pinch on content' },
  ['laser.scroll'] = { 'None', 'Thumbstick on content', 'Pinch drag on toolkit content that scrolls by dragging' },
  ['native/capture.chord'] = { 'Super+Shift+Escape', 'None', 'None' },
  ['native/safe-mode.reload'] = { 'F5', 'Hold both triggers for 2 seconds', 'None' },
  ['ui-host.activate'] = { 'Enter, Space, or keypad Enter', 'Lower face button', 'None' },
  ['ui-host.default-appearance'] = { 'None', 'Hold both thumbstick presses for 1.5 seconds', 'None' },
  ['ui-host.dismiss'] = { 'Escape', 'Upper face button', 'None' },
  ['ui-host.move-focus'] = { 'Arrow keys', 'Thumbstick in a direction', 'None' },
  ['ui-host.next-control'] = { 'Tab, or Shift+Tab for the previous one', 'None', 'None' },
}

local function label(described: bindings.Described?): string
  return if described then described.label else 'None'
end

test('the shipped desktop registers its default bindings at activation, and none is refused', function()
  local session = testing.boot(desktop.compose())
  local service = assert(session:observe(bindings.capability).service)
  local seen: { [string]: boolean } = {}
  for _, listed in service:list().bindings do
    expect.equal(listed.refused, nil, listed.id .. ' is accepted')
    local wanted = LABELS[listed.id]
    expect.truthy(wanted, listed.id .. ' is a shipped binding')
    expect.equal(
      table.concat({ label(listed.keyboardMouse), label(listed.controllers), label(listed.hands) }, ' | '),
      table.concat(wanted, ' | '),
      'the inputs of ' .. listed.id
    )
    seen[listed.id] = true
  end
  for id in LABELS do
    expect.truthy(seen[id], id .. ' is registered')
  end
  local reserved = false
  for _, listed in service:list().bindings do
    if listed.id == 'ui-host.default-appearance' then
      reserved = listed.reserved == 'every-context'
    end
  end
  expect.truthy(reserved, 'the default appearance binding holds its reservation in every context')
  session:close()
end)

return test
