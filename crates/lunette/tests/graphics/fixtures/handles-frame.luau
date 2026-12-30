-- Renders the frame that the handles plugin draws around a toolkit panel: nothing while the panel is unattended, and
-- its four edges and its scale handle, outside the panel, while a session shapes it.

local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local interaction = require '@lunette-contracts/interaction'
local surfaces = require '@lunette-contracts/surfaces'
local handles = require '@lunette-plugins/manipulation/handles'
local ui = require './support/ui'
local test = testing.suite()

local element = uiHost.element

local WIDTH, HEIGHT = 320, 200
-- The camera looks at the panel from half a metre in front, with a vertical field of view of 40 degrees.
local EYE = 0.5
local HALF_HEIGHT = EYE * math.tan(math.rad(20))
local HALF_WIDTH = HALF_HEIGHT * WIDTH / HEIGHT
-- The frame's thickness one metre from the head, where the head is placed.
local BAND = math.tan(math.rad(1))
-- How far the middle of the drawn outline lies from the panel's edge.
local OUTLINE = BAND / 8

-- The pixel at which a point in the panel's plane lies.
local function pixel(x: number, y: number): (number, number)
  return math.floor((1 + x / HALF_WIDTH) / 2 * WIDTH), math.floor((1 - y / HALF_HEIGHT) / 2 * HEIGHT)
end

-- The brightest of the pixels within two of the point's pixel, as the sum of its channels.
local function brightest(image: Image, x: number, y: number): number
  local px, py = pixel(x, y)
  local best = 0
  for dy = -2, 2 do
    for dx = -2, 2 do
      local r, g, b = image:getPixel(px + dx, py + dy)
      best = math.max(best, r + g + b)
    end
  end
  return best
end

test("a frame draws around a panel only while a session shapes it, outside the panel's content", function()
  local offered: surfaces.Service, service: interaction.Service
  local scene = ui.boot({}, { interaction.capability, surfaces.capability }, function(context: any)
    offered = context:require(surfaces.capability)
    service = context:require(interaction.capability)
    local host = context:require(uiHost.capability)
    host:registerKind(context, {
      name = 'test/plain',
      layout = {
        kind = 'container',
        style = function(): any
          return { grow = 1 }
        end,
      },
      visuals = { 'test/plain' },
    })
    host:registerVisual(context, 'test/plain', function(node: uiHost.Node, draw: uiHost.Draw)
      draw:box(nil, { fill = node.theme.colors.surface, radius = 0 })
    end)
    local panel = host:newPanel(context, { name = 'framed', width = 0.2, height = 0.12, pose = lovr.math.newMat4() })
    panel.root:bind {
      render = function()
        panel.root:submit(element('test/plain', {}))
      end,
    }
  end)
  -- The handles follow the workspace frame, whose store this fixture has not saved; the reader the scene installs
  -- answers only module paths.
  local read = lovr.filesystem.read
  lovr.filesystem.read = function(path: string): string?
    return if string.sub(path, 1, 1) == '@' then read(path) else nil
  end
  assert(scene.fixture.session):use(handles.definition, {})
  scene.fixture:pose('head', lovr.math.newMat4():translate(0, 0, 1))
  local eye, target = vector.pack(0, 0, EYE), vector.pack(0, 0, 0)
  local plain = ui.render(scene, WIDTH, HEIGHT, eye, target)

  local framed: interaction.Surface? = nil
  for _, surface in offered:all() do
    if surface.width == 0.2 then
      framed = surface
    end
  end
  local control = assert(service:begin(scene.owner, { target = assert(service:targetFor(assert(framed))) }))
  local shaped = ui.render(scene, WIDTH, HEIGHT, eye, target)
  ui.snapshot('handles-frame', shaped)

  local edges = {
    { name = 'right', x = 0.1 + OUTLINE, y = 0 },
    { name = 'left', x = -0.1 - OUTLINE, y = 0 },
    { name = 'top', x = 0, y = 0.06 + OUTLINE },
    { name = 'bottom', x = 0, y = -0.06 - OUTLINE },
  }
  for _, edge in edges do
    local before, after = brightest(plain, edge.x, edge.y), brightest(shaped, edge.x, edge.y)
    testing.expect.truthy(after > before + 0.3, `the {edge.name} edge draws while a session shapes the panel`)
  end
  local radius = BAND * 1.25 / 2
  local handleX, handleY = 0.1 + BAND / 4 + radius, -0.06 - BAND / 4 - radius
  testing.expect.truthy(
    brightest(shaped, handleX, handleY) > brightest(plain, handleX, handleY) + 0.3,
    'the scale handle draws beyond the bottom-right corner'
  )
  local cx, cy = pixel(0, 0)
  local r0, g0, b0 = plain:getPixel(cx, cy)
  local r1, g1, b1 = shaped:getPixel(cx, cy)
  testing.expect.near(r1 + g1 + b1, r0 + g0 + b0, 1e-6, "the frame leaves the panel's content alone")
  control:cancel 'user'
  scene.fixture:close()
end)

return test
