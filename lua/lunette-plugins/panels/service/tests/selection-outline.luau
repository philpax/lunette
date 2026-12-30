local testing = require '@testing'
local panels = require '@lunette-contracts/panels'
local selection = require '@lunette-contracts/selection'
local theme = require '@lunette-contracts/theme'
local expect = testing.expect
local test = testing.suite()

test('native selection goes around the header, joined or apart, follows the curve, and releases its meshes', function()
  local session = testing.boot { 'frame', 'drops', 'focus', 'bindings', 'interaction', 'theme', 'panels', 'selection' }
  local native = session.native
  local registered = session:observe(panels.capability)
  local selected = session:observe(selection.capability).service
  local colors = session:observe(theme.capability).service:current().colors
  local pass, recorder = native.events.pass, native.events.render
  local window = registered.service:fromWindow(registered.context, native.newWindow(1), {
    width = 0.8,
    height = 0.5,
    pose = lovr.math.newMat4():translate(0, 0, -2),
  })
  local mirror = registered.service:fromMonitor(registered.context, native.newMonitor 'mirror', { width = 0.6 })
  local function accentOf(panel: panels.Panel): any
    table.clear(native.events.draw)
    panel:draw(pass)
    for _, call in native.events.draw do
      local rgba = call.state.setColor
      if call[1] == 'draw' and rgba[1] == colors.accent[1] and rgba[2] == colors.accent[2] then
        return call[2]
      end
    end
    return nil
  end

  expect.falsy(accentOf(window), 'an unselected window without chrome draws no outline')
  window:attachFrame(registered.context, {
    headerHeight = 0.1,
    headerGap = 0.02,
    headerRadius = 0.02,
    borderThickness = 0.001,
    borderDepth = 0.01,
    borderColor = { 1, 1, 1, 1 },
  })
  expect.truthy(
    selected:replace { assert(selected:forSurface(window)), assert(selected:forSurface(mirror)) },
    'selects both panels'
  )
  pass:setColor(0.11, 0.22, 0.33, 1)
  local before = recorder:checkpoint()
  local flat = assert(accentOf(window))
  recorder:assertRestored(before)
  local bottom = 0
  for _, vertex in flat.vertices do
    bottom = math.min(bottom, vertex[2])
  end
  expect.truthy(bottom < -0.35, 'the accent surrounds the joined header below the window')
  expect.equal(accentOf(window), flat, 'an unchanged outline reuses its mesh')
  local monitorOutline = assert(accentOf(mirror), 'a selected monitor draws an accent outline')

  window:setCurve(-2, math.pi / 4, true)
  local bent = assert(accentOf(window))
  expect.truthy(flat.released, 'the changed silhouette releases the flat outline')
  local depth, bentBottom = 0, 0
  for _, vertex in bent.vertices do
    depth, bentBottom = math.min(depth, vertex[3]), math.min(bentBottom, vertex[2])
  end
  expect.truthy(depth < -0.02, 'the outline bends away along the tilted cylinder')
  expect.truthy(bentBottom < -0.355, 'and still surrounds the header, which stands apart from a curved panel')
  selected:clear()
  expect.falsy(accentOf(window), 'clearing selection removes the accent')
  expect.falsy(accentOf(mirror), 'clearing selection removes the monitor accent')
  expect.truthy(bent.released and monitorOutline.released, 'deselection releases both accent meshes')
  session:close()
end)

return test
