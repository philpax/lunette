-- Covers the cursor's appearance policies over window panels, monitor mirrors, toolkit panels, and empty space, and
-- its size, colour, and outline.
local testing = require '@testing'
local scene = require './support/scene'
local expect = testing.expect
local test = testing.suite()

-- Boots one panel of a kind ahead of the head under a configuration, and answers the cursor's draw calls over it.
local function over(kind: ('window' | 'monitor')?, config: { [string]: any }): { testing.DrawCall }
  local merged = table.clone(config)
  merged.headset = true
  local state = scene.boot { config = merged }
  scene.panel(state, 'ahead', { kind = kind, at = vector.pack(0, 0, -2) })
  scene.capture(state)
  scene.move(state, 0, 0, 'capture')
  scene.frame(state)
  scene.frame(state)
  local spheres = scene.spheres(state)
  scene.close(state)
  return spheres
end

test('by default a mirror shows the host cursor in its image and lunette draws none', function()
  expect.equal(#over('monitor', {}), 0, 'no lunette cursor over a mirror')
  expect.equal(#over('monitor', { mirrorCursor = 'host' }), 0, 'nor with the host policy')
  expect.equal(#over('monitor', { mirrorCursor = 'lunette' }), 2, 'the lunette policy draws the cursor and its outline')
end)

test('window and toolkit panels show the lunette cursor under every policy', function()
  expect.equal(#over('window', {}), 2, 'over a window, requested')
  expect.equal(#over('window', { windowCursor = 'lunette' }), 2, 'over a window, lunette')
  expect.equal(#over(nil, {}), 2, 'over a toolkit panel, requested')
  expect.equal(#over(nil, { toolkitCursor = 'lunette' }), 2, 'over a toolkit panel, lunette')
end)

test('the cursor keeps its angular size, takes its colours, and draws its outline first', function()
  local spheres = over('window', {
    cursorAngle = 0.01,
    outlineAngle = 0.005,
    hoverColor = { 0.1, 0.2, 0.3, 1 },
    outlineColor = { 0.9, 0.8, 0.7, 1 },
  })
  expect.equal(#spheres, 2, 'the outline and the cursor')
  expect.near(spheres[1][5] :: number, 2 * 0.015, 1e-6, 'the outline reaches past the cursor')
  expect.near(spheres[2][5] :: number, 2 * 0.01, 1e-6, 'the cursor is the angular size at its distance')
  local ring, fill = spheres[1].state.setColor, spheres[2].state.setColor
  expect.equal(ring[1], 0.9, 'the outline colour')
  expect.equal(fill[1], 0.1, 'the hover colour over a panel')
  local bare = over('window', { outlineAngle = 0 })
  expect.equal(#bare, 1, 'no outline at zero width')
end)

test('off panels the lunette cursor shows under every policy', function()
  local state = scene.boot { config = { headset = true, mirrorCursor = 'host' } }
  scene.capture(state)
  scene.move(state, 0, 0, 'capture')
  scene.frame(state)
  expect.equal(#scene.spheres(state), 2, 'the cursor and its outline over empty space')
  scene.close(state)
end)

return test
