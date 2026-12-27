-- Covers what a panel sends to the GPU: nothing new while it is still, its settings once in each frame, and new settings
-- when its size, its bend, or the theme changes. `host.luau` covers the scrim under a dialog.
local testing = require '@testing'
local expect = testing.expect
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local theme = require '@lunette-contracts/theme'
local uiHost = require '@lunette-contracts/ui-host'
local fixture = require '@testing/ui-host'
local element = uiHost.element

local test = testing.suite()

local ICON =
  [[<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8" fill="#fff"/></svg>]]

-- A panel with a box, two icons, and text, which are the three layers of a panel.
local function boot(): fixture.State
  local state = fixture.boot {
    width = 0.3,
    height = 0.2,
    setup = function(service: uiHost.Service, owner: plugin.Owner)
      fixture.registerKinds(service, owner, {})
      service:registerKind(owner, {
        name = 'test/icon',
        layout = {
          kind = 'container',
          style = function(): lunette.LayoutStyle
            return { width = 0.02, height = 0.02 }
          end,
        },
        visuals = { 'test/icon' },
      })
      service:registerVisual(owner, 'test/icon', function(_node: uiHost.Node, draw: uiHost.Draw)
        draw:image(nil, { source = { kind = 'svg', data = ICON }, tint = { 0.5, 1, 0, 0.75 } })
      end)
      service:registerKind(owner, {
        name = 'test/label',
        layout = {
          kind = 'text',
          text = function(): string
            return 'words'
          end,
          textStyle = function(_props: uiHost.Props, tokens: uiHost.Theme): lunette.LayoutTextStyle
            return { family = tokens.type.body.family, size = tokens.type.body.size }
          end,
        },
        visuals = { 'test/label' },
      })
      service:registerVisual(owner, 'test/label', function(_node: uiHost.Node, draw: uiHost.Draw)
        draw:text {}
      end)
    end,
  }
  fixture.show(
    state,
    element('test/column', {
      element('test/swatch', { key = 'box' }),
      element('test/icon', { key = 'first' }),
      element('test/icon', { key = 'second' }),
      element('test/label', { key = 'text' }),
    })
  )
  return state
end

type Frame = {
  -- The buffers that the frame made.
  made: number,
  -- What each send of a block held, by the block's name.
  sends: { [string]: { { number } } },
  draws: number,
}

local function frame(state: fixture.State): Frame
  local graphics = lovr.graphics :: any
  local newBuffer, made = graphics.newBuffer, 0
  graphics.newBuffer = function(...: any): any
    made += 1
    return newBuffer(...)
  end
  table.clear(state.fixture.native.events.draw)
  state.fixture:step(1 / 90)
  state.fixture:draw()
  graphics.newBuffer = newBuffer
  local result: Frame = { made = made, sends = {}, draws = 0 }
  for _, call in state.fixture.native.events.draw :: { any } do
    if call[1] == 'send' then
      local list = result.sends[call[2]] or {}
      result.sends[call[2]] = list
      list[#list + 1] = call[3][1]
    elseif call[1] == 'draw' then
      result.draws += 1
    end
  end
  return result
end

-- Draws until the atlas's workers have made the panel's glyphs and its motion has ended.
local function settle(state: fixture.State): Frame
  local deadline = os.clock() + 20
  repeat
    local current = frame(state)
    if current.made == 0 and current.sends.Glyphs then
      return current
    end
  until os.clock() > deadline
  error 'the panel never comes to rest'
end

test('a still panel uploads nothing, sends its settings once, and draws its text at once', function()
  local state = boot()
  local still = settle(state)
  expect.equal(#still.sends.Panel, 1, 'one block of settings for the three layers')
  expect.equal(#still.sends.Boxes, 1, 'the boxes')
  expect.equal(#still.sends.Image, 2, 'each icon')
  expect.equal(#still.sends.Glyphs, 1, 'the text')
  expect.equal(still.draws, 4, 'and a draw for each of them')
  expect.equal(frame(state).made, 0, 'the next frame uploads nothing either')
  local tint = still.sends.Image[1]
  expect.near(tint[9], (lovr.math.gammaToLinear(0.5, 1, 0)), 1e-5, 'an icon has a linear tint')
  expect.near(tint[12], 0.75, 1e-6, 'and its opacity')
  state.fixture:close()
end)

test('each setting of a panel reaches the GPU when it alone changes', function()
  local state = boot()
  settle(state)
  local themes = assert(assert(state.fixture.session):observe(theme.capability).service)
  local function settings(): { number }
    return frame(state).sends.Panel[1]
  end
  local width, height = state.panel:size()
  -- What changes, the slots of the block that follow it, and their values afterwards.
  local steps: { { read what: string, read change: () -> (), read slots: { [number]: number } } } = {
    {
      what = 'the width',
      change = function(): ()
        state.panel:setSize(width * 1.5, nil)
      end,
      slots = { [1] = width * 1.5, [2] = height },
    },
    {
      what = 'the height',
      change = function(): ()
        state.panel:setSize(nil, height * 1.25)
      end,
      slots = { [1] = width * 1.5, [2] = height * 1.25 },
    },
    {
      what = 'the curve, which draws the boxes on the grid that bends',
      change = function(): ()
        state.panel:setCurve(1.5, 0)
      end,
      slots = { [5] = 1.5, [6] = 1, [7] = 1, [8] = 0 },
    },
    {
      what = 'another curve',
      change = function(): ()
        state.panel:setCurve(0.5, 0)
      end,
      slots = { [5] = 0.5, [6] = 1 },
    },
    {
      what = 'the axis',
      change = function(): ()
        state.panel:setCurve(0.5, 0.25)
      end,
      slots = { [5] = 0.5, [7] = math.cos(0.25), [8] = math.sin(0.25) },
    },
  }
  local flat = settings()
  expect.equal(flat[6], 0, 'a flat panel draws its boxes on the mesh that does not bend')
  for _, step in steps do
    step.change()
    local sent = settings()
    for slot, value in step.slots do
      expect.near(sent[slot], value, 1e-5, `{step.what}: slot {slot}`)
    end
  end
  local dark = settings()[16]
  themes:setMode 'light'
  settle(state)
  local light = themes:current().colors.edgeLight[4]
  expect.truthy(math.abs(light - dark) > 0.1, 'the modes have different edges')
  expect.near(settings()[16], light, 1e-5, 'the edges of the theme')
  -- Closing checks that every buffer the panel made is released.
  state.fixture:close()
  state.fixture.native.events.render:assertResourcesReleased()
end)

return test
