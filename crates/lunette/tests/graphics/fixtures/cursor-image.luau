-- Renders the mouse cursor over a window panel: the lunette cursor while the window's client leaves the cursor to the
-- compositor, and the client's cursor image, with its hotspot at the cursor's point and its transparent pixels showing
-- what lies behind, once the client sets one.

local testing = require '@testing'
local surfaces = require '@lunette-contracts/surfaces'
local bindingsPlugin = require '@lunette-plugins/input/bindings'
local mousePointer = require '@lunette-plugins/input/mouse-pointer'
local ui = require './support/ui'
local expect = testing.expect
local test = testing.suite()

local WIDTH, HEIGHT = 320, 200
-- The camera looks at the panel from half a metre in front, with a vertical field of view of 40 degrees, and the head
-- is a metre in front, so the cursor's ray meets the panel at its centre.
local EYE = 0.5
local HALF_HEIGHT = EYE * math.tan(math.rad(20))
local HALF_WIDTH = HALF_HEIGHT * WIDTH / HEIGHT
-- The panel is 0.2 metres wide for 100 logical pixels, so a pixel of the client's image is two millimetres.
local PANEL_WIDTH, CONTENT = 0.2, 100
local SCALE = PANEL_WIDTH / CONTENT
-- The client's image: 24 by 32 pixels, its left half opaque green and its right half transparent, with its hotspot
-- four pixels from its left edge and two from its top.
local IMAGE_WIDTH, IMAGE_HEIGHT = 24, 32
local HOTSPOT_X, HOTSPOT_Y = 4, 2

-- The pixel at which a point in the panel's plane lies.
local function pixel(x: number, y: number): (number, number)
  return math.floor((1 + x / HALF_WIDTH) / 2 * WIDTH), math.floor((1 - y / HALF_HEIGHT) / 2 * HEIGHT)
end

-- The colour at a point of the client's image, given in its pixels from its top-left corner.
local function sample(image: Image, x: number, y: number): (number, number, number)
  local r, g, b = image:getPixel(pixel((x - HOTSPOT_X) * SCALE, (HOTSPOT_Y - y) * SCALE))
  return r, g, b
end

-- The client's cursor image as a texture whose pixels are premultiplied, as a Wayland buffer's are.
local function clientTexture(): Texture
  local pixels = lovr.data.newImage(IMAGE_WIDTH, IMAGE_HEIGHT, 'rgba8')
  for y = 0, IMAGE_HEIGHT - 1 do
    for x = 0, IMAGE_WIDTH - 1 do
      if x < IMAGE_WIDTH / 2 then
        pixels:setPixel(x, y, 0, 1, 0, 1)
      else
        pixels:setPixel(x, y, 0, 0, 0, 0)
      end
    end
  end
  return lovr.graphics.newTexture(pixels, { linear = true, mipmaps = false })
end

test("a window panel shows the lunette cursor, then the client's image with its hotspot at the cursor", function()
  local panels: { any } = {}
  local scene = ui.boot({}, { surfaces.capability }, function(context: any)
    local offered: surfaces.Service = context:require(surfaces.capability)
    offered:offer(context, {
      name = 'testing/cursor-panel',
      list = function(): { any }
        return panels
      end,
    })
  end)
  local native = scene.fixture.native
  local window = native.newWindow(1)
  local panel = {
    kind = 'window',
    source = window,
    name = 'cursor panel',
    dead = false,
    pose = lovr.math.newMat4(),
    width = PANEL_WIDTH,
    height = 0.12,
    contentWidth = CONTENT,
    contentHeight = CONTENT * 0.12 / PANEL_WIDTH,
  }
  function panel.raycast(self: any, origin: vector, direction: vector): (number?, number?, number?)
    if direction.z >= 0 then
      return nil, nil, nil
    end
    local distance = -origin.z / direction.z
    local x, y = origin.x + direction.x * distance, origin.y + direction.y * distance
    local u, v = x / self.width + 0.5, 0.5 - y / self.height
    if u < 0 or u > 1 or v < 0 or v > 1 then
      return nil, nil, nil
    end
    return u * self.contentWidth, v * self.contentHeight, distance
  end
  panel.project = panel.raycast
  function panel.sink(self: any): any
    return self.source.sink
  end
  function panel.onPointer(): () end
  function panel.setPose(self: any, pose: Mat4): ()
    self.pose:set(pose)
  end
  table.insert(panels, panel)

  -- The mouse pointer follows the workspace frame, whose store this fixture has not saved; the reader the scene
  -- installs answers only module paths.
  local read = lovr.filesystem.read
  lovr.filesystem.read = function(path: string): string?
    return if string.sub(path, 1, 1) == '@' then read(path) else nil
  end
  local session = assert(scene.fixture.session)
  session:use(bindingsPlugin.definition, {})
  session:use(mousePointer.definition, { cursorAngle = 0.02 })
  scene.fixture:pose('head', lovr.math.newMat4():translate(0, 0, 1))
  local eye, target = vector.pack(0, 0, EYE), vector.pack(0, 0, 0)
  local empty = ui.render(scene, WIDTH, HEIGHT, eye, target)

  native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  native.captureMouse { kind = 'move', x = 0, y = 0, dx = 0, dy = 0 }
  local lunette = ui.render(scene, WIDTH, HEIGHT, eye, target)

  local seat: any = nil
  for _, made in native.events.seats do
    if made.name == 'mouse' then
      seat = made
    end
  end
  assert(seat, 'the first mouse movement makes the mouse seat')
  seat.cursor = {
    kind = 'image',
    id = 7,
    width = IMAGE_WIDTH,
    height = IMAGE_HEIGHT,
    hotspotX = HOTSPOT_X,
    hotspotY = HOTSPOT_Y,
    crop = { x = 0, y = 0, width = 1, height = 1 },
    texture = clientTexture(),
    opaque = false,
  }
  local client = ui.render(scene, WIDTH, HEIGHT, eye, target)
  ui.snapshot('cursor-image', client)

  local function brightness(image: Image, x: number, y: number): number
    local r, g, b = image:getPixel(pixel(x, y))
    return r + g + b
  end
  expect.truthy(
    brightness(lunette, 0, 0) > brightness(empty, 0, 0) + 0.3,
    'the lunette cursor draws at the centre while the client leaves the cursor to the compositor'
  )
  local r, g, b = sample(client, 6, 20)
  expect.truthy(g > 0.9 and r < 0.1 and b < 0.1, "the image's opaque half draws green")
  local br, bg, bb = sample(empty, 18, 20)
  r, g, b = sample(client, 18, 20)
  expect.near(r + g + b, br + bg + bb, 0.02, "the image's transparent half shows what lies behind it")
  br, bg, bb = sample(empty, IMAGE_WIDTH - 0.5, 20)
  r, g, b = sample(client, IMAGE_WIDTH - 0.5, 20)
  expect.near(r + g + b, br + bg + bb, 0.02, "the image's right edge does not pick up its left edge's pixels")
  br, bg, bb = sample(empty, -3, 20)
  r, g, b = sample(client, -3, 20)
  expect.near(r + g + b, br + bg + bb, 0.02, "nothing draws left of the image, past its hotspot's offset")
  r, g, b = sample(client, 6, -3)
  br, bg, bb = sample(empty, 6, -3)
  expect.near(r + g + b, br + bg + bb, 0.02, 'nothing draws above the image')
  r, g, b = sample(client, HOTSPOT_X, HOTSPOT_Y)
  expect.truthy(g > 0.9 and r < 0.1, 'the image replaces the lunette cursor at the hotspot')
  scene.fixture:close()
end)

return test
