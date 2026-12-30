-- Renders the gizmo that the gizmo plugin draws on a selected toolkit panel: nothing before the panel is selected, and
-- then each translation arrow and rotation ring in its axis's colour, the scale and done handles beyond the panel's
-- corners, and the panel's content unchanged between the handles.

local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local interaction = require '@lunette-contracts/interaction'
local selectionContract = require '@lunette-contracts/selection'
local surfaces = require '@lunette-contracts/surfaces'
local selectionPlugin = require '@lunette-plugins/manipulation/selection'
local gizmo = require '@lunette-plugins/manipulation/gizmo'
local geometry = require '@lunette-plugins/manipulation/gizmo-geometry'
local ui = require './support/ui'
local test = testing.suite()

local element = uiHost.element

local WIDTH, HEIGHT = 320, 200
-- The camera looks at the panel from half a metre in front, with a vertical field of view of 40 degrees.
local EYE = 0.5
local HALF_HEIGHT = EYE * math.tan(math.rad(20))
local HALF_WIDTH = HALF_HEIGHT * WIDTH / HEIGHT

-- The pixel at which a point in front of the panel lies.
local function pixel(point: vector): (number, number)
  local scale = EYE / (EYE - point.z)
  local x, y = point.x * scale, point.y * scale
  return math.floor((1 + x / HALF_WIDTH) / 2 * WIDTH), math.floor((1 - y / HALF_HEIGHT) / 2 * HEIGHT)
end

-- Whether a channel stands above both others in a pixel within one of the point's pixel.
local function dominant(image: Image, point: vector, channel: number): boolean
  local px, py = pixel(point)
  for dy = -1, 1 do
    for dx = -1, 1 do
      local color = { image:getPixel(px + dx, py + dy) }
      local stands = true
      for index = 1, 3 do
        if index ~= channel and color[index] > color[channel] - 0.15 then
          stands = false
        end
      end
      if stands then
        return true
      end
    end
  end
  return false
end

-- The brightest pixel within one of the point's pixel, as the sum of its channels.
local function brightest(image: Image, point: vector): number
  local px, py = pixel(point)
  local best = 0
  for dy = -1, 1 do
    for dx = -1, 1 do
      local r, g, b = image:getPixel(px + dx, py + dy)
      best = math.max(best, r + g + b)
    end
  end
  return best
end

local function middle(placement: geometry.Placement, kind: geometry.Kind, axis: number): vector
  for _, which in geometry.HANDLES do
    if which.kind == kind and which.axis == axis then
      local shape = geometry.shape(placement, which)
      if shape.kind == 'arrow' then
        return (shape.neck + shape.tip) / 2
      elseif shape.kind == 'ring' then
        return shape.centre + (shape.u + shape.v) * (shape.radius / math.sqrt(2))
      end
      return shape.centre
    end
  end
  error(`no {kind} handle about {axis}`)
end

test('a gizmo draws its handles on the selected panel in their axes colours, and leaves the content alone', function()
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
    local panel = host:newPanel(context, { name = 'selected', width = 0.2, height = 0.12, pose = lovr.math.newMat4() })
    panel.root:bind {
      render = function()
        panel.root:submit(element('test/plain', {}))
      end,
    }
  end)
  -- The gizmo follows the workspace frame, whose store this fixture has not saved; the reader the scene installs
  -- answers only module paths.
  local read = lovr.filesystem.read
  lovr.filesystem.read = function(path: string): string?
    return if string.sub(path, 1, 1) == '@' then read(path) else nil
  end
  local session = assert(scene.fixture.session)
  session:use(selectionPlugin.definition, {})
  session:use(gizmo.definition, {})
  local selection = assert(session:observe(selectionContract.capability).service)
  scene.fixture:pose('head', lovr.math.newMat4():translate(0, 0, 1))
  local eye, target = vector.pack(0, 0, EYE), vector.pack(0, 0, 0)
  local plain = ui.render(scene, WIDTH, HEIGHT, eye, target)

  local selected: interaction.Surface? = nil
  for _, surface in offered:all() do
    if surface.width == 0.2 then
      selected = surface
    end
  end
  local panel = assert(selected)
  assert(selection:select(assert(service:targetFor(panel))), 'the panel is selected')
  local shown = ui.render(scene, WIDTH, HEIGHT, eye, target)
  ui.snapshot('gizmo', shown)

  local placement = geometry.place(
    { pose = assert(panel.pose), width = 0.2, height = 0.12, curve = 0, curveAxis = 0 },
    { head = vector.pack(0, 0, 1), angle = math.rad(6), frameAxes = false }
  )
  local expect = testing.expect
  for axis, name in { 'x', 'y' } do
    local point = middle(placement, 'move', axis)
    expect.truthy(not dominant(plain, point, axis), `nothing draws the {name} arrow before the selection`)
    expect.truthy(dominant(shown, point, axis), `the {name} arrow draws in its axis's colour over the rings`)
  end
  expect.truthy(dominant(shown, middle(placement, 'turn', 3), 3), 'the ring about z draws in blue')
  expect.truthy(dominant(shown, middle(placement, 'plane', 3), 3), 'and so does the plane handle across x and y')
  expect.truthy(dominant(shown, middle(placement, 'done', 0), 2), 'the done handle draws in green')
  local ball = middle(placement, 'scale', 0)
  expect.truthy(brightest(shown, ball) > brightest(plain, ball) + 0.3, 'the scale handle draws')
  -- A corner of the panel lies between the handles.
  local corner = vector.pack(-0.09, -0.05, 0)
  local cx, cy = pixel(corner)
  local r0, g0, b0 = plain:getPixel(cx, cy)
  local r1, g1, b1 = shown:getPixel(cx, cy)
  expect.near(r1 + g1 + b1, r0 + g0 + b0, 1e-6, "the gizmo leaves the panel's content between its handles alone")
  selection:clear()
  scene.fixture:close()
end)

return test
