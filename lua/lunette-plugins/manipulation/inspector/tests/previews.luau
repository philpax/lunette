-- Covers how the Transform section edits: a dial or slider previews within one live session, its release commits one
-- change, a drag back to its start and closing the popup revert a preview, the section's undo and redo apply the
-- history, an entry that is not a number changes nothing, and a field that the lock or the target refuses is disabled.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local panelsContract = require '@lunette-contracts/panels'
local facing = require '@lunette-plugins/manipulation/facing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local function yaw(env: fixture.Fixture): number
  return math.deg((facing.angles(facing.orientation(env.window.pose))))
end

local function dial(env: fixture.Fixture): uiHost.Node
  return assert(env:node 'orientation/dials/yaw', 'the yaw dial')
end

test('a dial previews within one live session, and its release commits one change that undo and redo apply', function()
  local env = fixture.new()
  env:open()
  local target = assert(env.service:targetFor(env.window :: any))
  dial(env).props.onChange(45)
  env.running:step()
  expect.near(yaw(env), 45, 1e-3, 'the preview turns the window at once')
  local session = assert(env.service:sessionOf(target), 'within a live session')
  expect.equal(#env.history:view().entries, 0, 'the preview commits nothing')
  expect.equal(dial(env).props.value, 0, 'the dial keeps the value its preview started from')
  dial(env).props.onChange(60)
  expect.equal(env.service:sessionOf(target), session, 'the drag continues the same session')
  dial(env).props.onCommit(60)
  env.running:step()
  expect.falsy(session.live, 'the release commits the session')
  expect.near(yaw(env), 60, 1e-3, 'at the released value')
  expect.equal(#env.history:view().entries, 1, 'as one change in the history')
  expect.equal(env:shown 'yaw', '60', 'which the entry shows')
  local undo = assert(env:node 'actions/undo', 'the section offers undo')
  expect.truthy(string.find(undo.props.label, '^Undo .'), 'named for the change it reverts')
  env:click 'actions/undo'
  expect.near(yaw(env), 0, 1e-3, 'undo in the section reverts the change')
  expect.equal(assert(env:node 'actions/undo').props.disabledReason, 'Nothing to undo', 'and nothing is left to undo')
  env:click 'actions/redo'
  expect.near(yaw(env), 60, 1e-3, 'redo in the section applies it again')
  env:close()
end)

test('a drag back to its start and closing the popup each revert a preview that has not committed', function()
  local env = fixture.new()
  env:open()
  local target = assert(env.service:targetFor(env.window :: any))
  dial(env).props.onChange(45)
  env.running:step()
  -- A cancelled drag reports the value the dial shows, which is the value its preview started from.
  dial(env).props.onChange(dial(env).props.value)
  env.running:step()
  expect.equal(env.service:sessionOf(target), nil, 'a drag back to its start ends the preview')
  expect.near(yaw(env), 0, 1e-3, 'and restores the window')
  dial(env).props.onChange(45)
  env.running:step()
  local session = assert(env.service:sessionOf(target))
  env:dismiss()
  expect.equal(env:node 'title', nil, 'a press outside closes the popup')
  -- The section unmounts, and so reverts its preview, once the popup has faded out.
  for _ = 1, 60 do
    if not session.live then
      break
    end
    env.running:step()
  end
  expect.falsy(session.live, 'which ends the preview')
  expect.near(yaw(env), 0, 1e-3, 'and reverts it')
  expect.equal(#env.history:view().entries, 0, 'so nothing enters the history')
  env:close()
end)

test('the popup keeps its place and size while its slider scales the panel', function()
  local env = fixture.new()
  env:open()
  local function slider(): Mat4
    return assert(env:node 'size/factor-slider', 'the factor slider'):pose()
  end
  local before = lovr.math.newMat4(slider())
  assert(env:node 'size/factor-slider').props.onChange(2)
  env.running:step()
  env.running:step()
  expect.near(env.window.width, 1.6, 1e-9, 'the panel is twice as wide')
  local held, now = { before:unpack(true) }, { slider():unpack(true) }
  for index, element in held do
    expect.near(now[index], element, 1e-6, 'the slider stays under the pointer that drags it')
  end
  env:close()
end)

test('the scale factor slider previews a scale and commits it on release', function()
  local env = fixture.new()
  env:open()
  local slider = assert(env:node 'size/factor-slider', 'the factor slider')
  expect.equal(slider.props.value, 1, 'it starts at the width the popup opened with')
  slider.props.onChange(1.5)
  env.running:step()
  expect.near(env.window.width, 1.2, 1e-6, 'the preview scales the window')
  expect.equal(#env.history:view().entries, 0, 'without committing')
  assert(env:node 'size/factor-slider').props.onCommit(1.5)
  env.running:step()
  expect.near(env.window.width, 1.2, 1e-6, 'the release keeps the scale')
  expect.equal(#env.history:view().entries, 1, 'and commits it')
  expect.equal(env:shown 'factor', '1.5', 'which the entry shows')
  env:close()
end)

test('the density slider returns to its centre, so its changes add up, and the window keeps its width', function()
  local env = fixture.new()
  env:open()
  local function slider(): uiHost.Node
    return assert(env:node 'content/density-slider', 'the density slider')
  end
  local function turn(position: number): string
    slider().props.onChange(position)
    env.running:step()
    expect.near(env.window.width, 0.8, 1e-6, 'the preview keeps the width')
    slider().props.onCommit(position)
    local asked = env.source.requests[#env.source.requests]
    env.source:answer(asked.width, asked.height)
    env.running:step()
    env.running:step()
    expect.near(env.window.width, 0.8, 1e-6, 'and so does the release')
    expect.equal(slider().props.value, 0, 'the slider stays at its centre')
    return `{asked.width}x{asked.height}`
  end
  expect.equal(turn(1), '1600x1200', 'the right end doubles the content')
  expect.equal(turn(0.5), `{math.round(1600 * 2 ^ 0.5)}x{math.round(1200 * 2 ^ 0.5)}`, 'the next goes on from there')
  expect.equal(#env.history:view().entries, 2, 'and each is one change in the history')
  slider().props.onChange(-1)
  env.running:step()
  slider().props.onChange(0)
  env.running:step()
  expect.equal(
    env.service:sessionOf(assert(env.service:targetFor(env.window :: any))),
    nil,
    'the centre reverts a drag'
  )
  env:close()
end)

test('an entry that is not a number is marked, and the lock and the target disable what they refuse', function()
  local env = fixture.new { monitor = true }
  env:open()
  env:enter('x', '1.5m')
  expect.truthy(assert(env:node(fixture.ENTRIES.x)).props.invalid, 'the entry is marked invalid')
  expect.near(facing.position(env.window.pose).x, 0, 1e-6, 'and the window stays')
  expect.equal(#env.history:view().entries, 0, 'with nothing committed')
  local window = (env.window :: any) :: panelsContract.Panel
  window:setTransformLocked(env.owner, true)
  env.running:step()
  env.running:step()
  for _, field in { 'x', 'yaw', 'width', 'contentWidth', 'density' } do
    local entry = assert(env:node((fixture.ENTRIES :: any)[field]))
    expect.truthy(entry.props.disabled, `the lock disables the {field} entry`)
    expect.equal(entry.props.disabledReason, 'The transform lock is on.', 'and states why')
  end
  expect.truthy(dial(env).props.disabled, 'and the dials')
  window:setTransformLocked(env.owner, false)
  env.running:step()
  env.running:step()
  expect.falsy(assert(env:node(fixture.ENTRIES.x)).props.disabled, 'unlocking enables them again')
  env:dismiss()
  local mirror = `{fixture.MONITOR}:header/band/settings`
  local gear = assert(env.host:find(`{mirror}/gear`), 'the monitor has a Settings control')
  env.running:click({
    pose = gear:pose(),
    width = 1,
    height = 1,
    logicalWidth = 1,
    logicalHeight = 1,
    visible = true,
  }, 0.5, 0.5)
  env.running:step()
  env.running:step()
  local section = `{mirror}/popup/sections/{uiHost.keyOf 'desktop/inspector/section'}/transform`
  local content = assert(env.host:find(`{section}/{fixture.ENTRIES.contentWidth}`), 'the mirror shows its content size')
  expect.truthy(content.props.disabled, 'which is not editable')
  expect.equal(content.props.disabledReason, "This panel's content size is fixed.", 'because it is fixed')
  local density = assert(env.host:find(`{section}/{fixture.ENTRIES.density}`))
  expect.truthy(density.props.disabled, 'and a density changes the content size, so it is fixed too')
  local width = assert(env.host:find(`{section}/{fixture.ENTRIES.width}`))
  expect.falsy(width.props.disabled, 'while the width scales the mirror')
  env:close()
end)

return test
