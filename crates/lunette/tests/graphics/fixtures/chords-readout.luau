-- Renders the readout that the keyboard chords draw below a selected toolkit panel: nothing before a keyboard
-- manipulation, and then a line of ink on a backing below the panel's lower edge while one is live, with the panel's
-- content unchanged.

local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local interaction = require '@lunette-contracts/interaction'
local selectionContract = require '@lunette-contracts/selection'
local surfaces = require '@lunette-contracts/surfaces'
local bindingsPlugin = require '@lunette-plugins/input/bindings'
local selectionPlugin = require '@lunette-plugins/manipulation/selection'
local chords = require '@lunette-plugins/manipulation/chords'
local ui = require './support/ui'
local test = testing.suite()

local element = uiHost.element

local WIDTH, HEIGHT = 320, 200
-- The camera looks at the panel from half a metre in front, with a vertical field of view of 40 degrees.
local EYE = 0.5
local HALF_HEIGHT = EYE * math.tan(math.rad(20))
local HALF_WIDTH = HALF_HEIGHT * WIDTH / HEIGHT
-- The readout's text height one metre from the head, where the head is placed, and the middle of its line, below the
-- panel's lower edge by the height and its margin.
local TEXT = math.tan(math.rad(1.2))
local LINE = -0.06 - TEXT * 1.4

-- The pixel at which a point in the panel's plane lies.
local function pixel(x: number, y: number): (number, number)
  return math.floor((1 + x / HALF_WIDTH) / 2 * WIDTH), math.floor((1 - y / HALF_HEIGHT) / 2 * HEIGHT)
end

-- The least and the greatest brightness, as the sum of the channels, across the middle of the readout's line.
local function spread(image: Image): (number, number)
  local least, most = math.huge, 0
  -- Sample below the selection outline, which is already present before manipulation.
  local left, top = pixel(-0.03, LINE + TEXT * 0.35)
  local right, bottom = pixel(0.03, LINE - TEXT / 2)
  for y = top, bottom do
    for x = left, right do
      local r, g, b = image:getPixel(x, y)
      least, most = math.min(least, r + g + b), math.max(most, r + g + b)
    end
  end
  return least, most
end

test('a keyboard manipulation draws its readout below the panel, and leaves the content alone', function()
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
    local panel = host:newPanel(context, { name = 'moved', width = 0.2, height = 0.12, pose = lovr.math.newMat4() })
    panel.root:bind {
      render = function()
        panel.root:submit(element('test/plain', {}))
      end,
    }
  end)
  -- The chords follow the workspace frame, whose store this fixture has not saved; the reader the scene installs
  -- answers only module paths.
  local read = lovr.filesystem.read
  lovr.filesystem.read = function(path: string): string?
    return if string.sub(path, 1, 1) == '@' then read(path) else nil
  end
  local session = assert(scene.fixture.session)
  session:use(bindingsPlugin.definition, {})
  session:use(selectionPlugin.definition, {})
  session:use(chords.definition, {})
  local selection = assert(session:observe(selectionContract.capability).service)
  scene.fixture:pose('head', lovr.math.newMat4():translate(0, 0, 1))
  local eye, target = vector.pack(0, 0, EYE), vector.pack(0, 0, 0)

  local selected: interaction.Surface? = nil
  for _, surface in offered:all() do
    if surface.width == 0.2 then
      selected = surface
    end
  end
  local panel = assert(selected)
  local moved = assert(service:targetFor(panel))
  assert(selection:select(moved), 'the panel is selected')
  local plain = ui.render(scene, WIDTH, HEIGHT, eye, target)

  local held = scene.fixture.native.events.held
  held.lgui, held.g = true, true
  lovr.keypressed('lgui', 0, false)
  lovr.keypressed('g', 0, false)
  held.lgui, held.g = nil, nil
  local live = assert(service:sessionOf(moved), 'Super+G starts a keyboard manipulation')
  local shown = ui.render(scene, WIDTH, HEIGHT, eye, target)
  ui.snapshot('chords-readout', shown)

  local expect = testing.expect
  local least, most = spread(plain)
  expect.truthy(most - least < 0.05, 'nothing draws below the panel before the manipulation')
  least, most = spread(shown)
  expect.truthy(most - least > 0.5, "the readout's ink stands out from its backing below the panel")
  local cx, cy = pixel(0, 0)
  local r0, g0, b0 = plain:getPixel(cx, cy)
  local r1, g1, b1 = shown:getPixel(cx, cy)
  expect.near(r1 + g1 + b1, r0 + g0 + b0, 1e-6, "the readout leaves the panel's content alone")
  lovr.keypressed('escape', 0, false)
  expect.falsy(live.live, 'Escape ends the manipulation')
  selection:clear()
  scene.fixture:close()
end)

return test
