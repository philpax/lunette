-- Covers the cursor's appearance policies over window panels, monitor mirrors, toolkit panels, and empty space: the
-- image a window's client requests and its quad across a crop change, its hidden cursor, the host cursor in a
-- mirror's image, an input-locked panel, and the lunette cursor's size, colour, and outline.
local testing = require '@testing'
local scene = require './support/scene'
local expect = testing.expect
local test = testing.suite()

-- The client's texture, 48 by 64 texels for an image of 24 by 32 surface pixels at a buffer scale of 2.
local TEXTURE = table.freeze {
  name = 'cursor texture',
  getDimensions = function(): (number, number)
    return 48, 64
  end,
}

type Over = {
  read kind: ('window' | 'monitor')?,
  read config: { [string]: any }?,
  -- The cursor the client under the mouse's seat sets.
  read cursor: { [string]: any }?,
  -- How the mirror shows the host cursor.
  read hostCursor: ('embedded' | 'absent')?,
  read locked: boolean?,
}

-- Boots one panel of a kind two metres ahead of the head, a thousand pixels to its metre, and answers the frame's
-- draw calls with the cursor over the panel's centre.
local function over(options: Over): { testing.DrawCall }
  local merged = table.clone(options.config or {})
  merged.headset = true
  local state = scene.boot { config = merged }
  local panel = scene.panel(state, 'ahead', { kind = options.kind, at = vector.pack(0, 0, -2) })
  if options.hostCursor then
    panel.source.hostCursor = options.hostCursor
  end
  panel.locked = options.locked
  scene.capture(state)
  scene.move(state, 0, 0, 'capture')
  assert(scene.seat(state)).cursor = options.cursor :: any
  scene.frame(state)
  scene.frame(state)
  local calls = table.clone(state.native.events.draw)
  scene.close(state)
  return calls
end

local function spheres(calls: { testing.DrawCall }): { testing.DrawCall }
  local found = {}
  for _, call in calls do
    if call[1] == 'sphere' then
      table.insert(found, call)
    end
  end
  return found
end

local function images(calls: { testing.DrawCall }): { testing.DrawCall }
  local found = {}
  for _, call in calls do
    if call[1] == 'draw' and call.state.setMaterial and call.state.setMaterial[1] == TEXTURE then
      table.insert(found, call)
    end
  end
  return found
end

local function bounds(call: testing.DrawCall): (vector, vector)
  local low = vector.pack(math.huge, math.huge, math.huge)
  local high = vector.pack(-math.huge, -math.huge, -math.huge)
  for _, point in assert(call.points) do
    low = vector.min(low, point)
    high = vector.max(high, point)
  end
  return low, high
end

local function image(fields: { [string]: any }?): { [string]: any }
  local made: { [string]: any } = {
    kind = 'image',
    id = 7,
    width = 24,
    height = 32,
    hotspotX = 4,
    hotspotY = 2,
    crop = { x = 0, y = 0, width = 1, height = 1 },
    texture = TEXTURE,
    opaque = false,
  }
  for key, value in fields or {} do
    made[key] = value
  end
  return made
end

test('by default a mirror shows the host cursor in its image and lunette draws none', function()
  expect.equal(#spheres(over { kind = 'monitor' }), 0, 'no lunette cursor over a mirror')
  expect.equal(
    #spheres(over { kind = 'monitor', config = { mirrorCursor = 'lunette' } }),
    2,
    'the lunette policy draws the cursor and its outline'
  )
end)

test('a mirror whose capture leaves the host cursor out shows the lunette cursor under every policy', function()
  for _, policy in { 'requested', 'lunette' } do
    local calls = over { kind = 'monitor', config = { mirrorCursor = policy }, hostCursor = 'absent' }
    expect.equal(#spheres(calls), 2, `the lunette cursor under the {policy} policy`)
  end
end)

test('an input-locked mirror or window shows the lunette cursor, because no cursor there follows the mouse', function()
  expect.equal(#spheres(over { kind = 'monitor', locked = true }), 2, 'a locked mirror whose image carries the cursor')
  local calls = over { kind = 'window', locked = true, cursor = image() }
  expect.equal(#images(calls), 0, 'no client image over a locked window')
  expect.equal(#spheres(calls), 2, 'the lunette cursor instead')
end)

test("a window panel shows the image its client sets, with the hotspot at the cursor's point", function()
  local calls = over { kind = 'window', cursor = image() }
  expect.equal(#spheres(calls), 0, 'no lunette cursor beside the image')
  local drawn = images(calls)
  expect.equal(#drawn, 1, 'the image draws once')
  local low, high = bounds(drawn[1])
  -- A pixel is a millimetre, and the hotspot sits four pixels from the image's left edge and two from its top.
  expect.near(low.x, -0.004, 1e-6, 'left edge')
  expect.near(high.x, 0.02, 1e-6, 'right edge')
  expect.near(high.y, 0.002, 1e-6, 'top edge')
  expect.near(low.y, -0.03, 1e-6, 'bottom edge')
  expect.near(low.z, -2, 1e-6, "the image lies at the cursor's point")
  expect.near(high.z, -2, 1e-6, 'the image faces the head')
  local state = drawn[1].state
  expect.equal(state.setDepthTest[1], nil, 'the image is an overlay, as the lunette cursor is')
  expect.equal(state.setBlendMode[2], 'premultiplied', 'client pixels are premultiplied')
end)

test('a cropped image samples only its crop, half a texel inside its edges', function()
  local drawn = images(over { kind = 'window', cursor = image { crop = { x = 0, y = 0.5, width = 1, height = 0.5 } } })
  local mesh = drawn[1][2] :: any
  local lowU, highU, lowV, highV = math.huge, -math.huge, math.huge, -math.huge
  for _, vertex in mesh.vertices do
    lowU, highU = math.min(lowU, vertex[7]), math.max(highU, vertex[7])
    lowV, highV = math.min(lowV, vertex[8]), math.max(highV, vertex[8])
  end
  expect.near(lowU, 0.5 / 48, 1e-9, 'the left edge samples the first texel column')
  expect.near(highU, 1 - 0.5 / 48, 1e-9, 'the right edge samples the last texel column')
  expect.near(lowV, 0.5 + 0.5 / 64, 1e-9, 'the top edge samples the crop')
  expect.near(highV, 1 - 0.5 / 64, 1e-9, 'the bottom edge does not wrap to the top')
end)

test('a new crop rebuilds the image quad and releases the old one', function()
  local state = scene.boot { config = { headset = true } }
  scene.panel(state, 'ahead', { kind = 'window', at = vector.pack(0, 0, -2) })
  scene.capture(state)
  scene.move(state, 0, 0, 'capture')
  local seat = assert(scene.seat(state))
  seat.cursor = image() :: any
  scene.frame(state)
  local first = assert(images(state.native.events.draw)[1], 'the image draws')[2] :: any
  scene.frame(state)
  expect.equal(images(state.native.events.draw)[1][2], first, 'an unchanged crop keeps its quad')
  seat.cursor = image { crop = { x = 0.5, y = 0, width = 0.5, height = 1 } } :: any
  scene.frame(state)
  local second = images(state.native.events.draw)[1][2] :: any
  expect.truthy(second ~= first, 'a new crop makes a new quad')
  expect.truthy(first.released, 'and releases the old one')
  local lowU = math.huge
  for _, vertex in second.vertices do
    lowU = math.min(lowU, vertex[7])
  end
  expect.near(lowU, 0.5 + 0.5 / 48, 1e-9, 'the new quad samples the new crop')
  scene.close(state)
end)

test('a window whose client hides its cursor shows none, and the default cursor shows the lunette cursor', function()
  local hidden = over { kind = 'window', cursor = { kind = 'hidden' } }
  expect.equal(#spheres(hidden) + #images(hidden), 0, 'nothing over a hidden cursor')
  expect.equal(#spheres(over { kind = 'window', cursor = { kind = 'default' } }), 2, 'the compositor cursor is lunette')
end)

test('an image the frame cannot draw stands as the lunette cursor', function()
  local calls = over { kind = 'window', cursor = image { texture = false } }
  expect.equal(#images(calls), 0, 'no image without a texture')
  expect.equal(#spheres(calls), 2, 'the lunette cursor instead')
end)

test('the lunette policy ignores the client, and toolkit panels show the lunette cursor', function()
  local calls = over { kind = 'window', config = { windowCursor = 'lunette' }, cursor = image() }
  expect.equal(#images(calls), 0, 'no client image')
  expect.equal(#spheres(calls), 2, 'the lunette cursor')
  expect.equal(#spheres(over { config = {} }), 2, 'a toolkit panel requests no cursor, so it shows the lunette cursor')
end)

test('a manipulation shows the lunette cursor over a window whose client hides its cursor', function()
  local state = scene.boot { config = { headset = true } }
  scene.panel(state, 'ahead', { kind = 'window', at = vector.pack(0, 0, -2) })
  scene.capture(state)
  scene.move(state, 0, 0, 'capture')
  assert(scene.seat(state)).cursor = { kind = 'hidden' }
  scene.frame(state)
  expect.equal(#scene.spheres(state), 0, 'the hidden cursor shows nothing')
  local native = state.native
  native.captureKey('lgui', 'press', { super = true })
  native.captureMouse { kind = 'press', x = 0, y = 0, button = 1 }
  scene.frame(state)
  scene.move(state, 20, 0, 'capture')
  scene.frame(state)
  expect.equal(#scene.spheres(state), 2, 'the client does not follow the grab, so the lunette cursor shows')
  native.captureMouse { kind = 'release', x = 0, y = 0, button = 1 }
  native.captureKey('lgui', 'release')
  scene.frame(state)
  scene.close(state)
end)

test('the cursor keeps its angular size, takes its colours, and draws its outline first', function()
  local drawn = spheres(over {
    kind = 'window',
    config = {
      cursorAngle = 0.01,
      outlineAngle = 0.005,
      hoverColor = { 0.1, 0.2, 0.3, 1 },
      outlineColor = { 0.9, 0.8, 0.7, 1 },
    },
  })
  expect.equal(#drawn, 2, 'the outline and the cursor')
  expect.near(drawn[1][5] :: number, 2 * 0.015, 1e-6, 'the outline reaches past the cursor')
  expect.near(drawn[2][5] :: number, 2 * 0.01, 1e-6, 'the cursor is the angular size at its distance')
  local ring, fill = drawn[1].state.setColor, drawn[2].state.setColor
  expect.equal(ring[1], 0.9, 'the outline colour')
  expect.equal(fill[1], 0.1, 'the hover colour over a panel')
  expect.equal(#spheres(over { kind = 'window', config = { outlineAngle = 0 } }), 1, 'no outline at zero width')
end)

test('off panels the lunette cursor shows under every policy', function()
  local state = scene.boot { config = { headset = true, windowCursor = 'lunette', mirrorCursor = 'lunette' } }
  scene.capture(state)
  scene.move(state, 0, 0, 'capture')
  scene.frame(state)
  expect.equal(#scene.spheres(state), 2, 'the cursor and its outline over empty space')
  scene.close(state)
end)

return test
