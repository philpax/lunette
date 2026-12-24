-- Covers what the host keeps from one frame to the next. A long run of random changes to a panel is compared after every
-- frame with the work done in full: every node's placement, the channels at rest, and what a hit test finds.
local testing = require '@testing'
local fixture = require '@testing/ui-host'
local layout = require '../private/layout'
local input = require '../private/input'
local records = require '../private/records'
local uiHost = require '@lunette-contracts/ui-host'
local expect = testing.expect
local test = testing.suite()

local PLACED = { 'x', 'y', 'z', 'left', 'top', 'right', 'bottom' }

-- Records the panels that the host places.
local panels: { [records.Panel]: boolean } = {}
local place = layout.place
layout.place = function(panel: records.Panel): ()
  panels[panel] = true
  place(panel)
end

-- A small generator of its own, so a failure repeats.
local seed = 1
local function random(limit: number): number
  seed = (seed * 48271) % 2147483647
  return seed % limit + 1
end

local function placement(panel: records.Panel): { [records.Node]: { number } }
  local result: { [records.Node]: { number } } = {}
  for _, node in panel.nodes do
    local values: { number } = {}
    for index, name in PLACED do
      values[index] = (node :: any)[name]
    end
    result[node] = values
  end
  return result
end

-- The node that a hit test finds when it visits every node.
local function deepest(panel: records.Panel, x: number, y: number): records.Node?
  local function visit(node: records.Node): records.Node?
    local inside = x >= node.x and y >= node.y and x <= node.x + node.width and y <= node.y + node.height
    if node.kind.registration.clip and not inside then
      return nil
    end
    for index = #node.children, 1, -1 do
      local found = visit(node.children[index])
      if found then
        return found
      end
    end
    return if inside then node else nil
  end
  return if panel.root then visit(panel.root) else nil
end

local function check(after: string): ()
  for panel in panels do
    if panel.dead then
      panels[panel] = nil
      continue
    end
    expect.falsy(panel.unplaced, `{after}: the drawn panel is placed`)
    local kept = placement(panel)
    panel.unplaced = true
    place(panel)
    for node, values in placement(panel) do
      for index, name in PLACED do
        expect.equal(kept[node][index], values[index], `{after}: the {name} of {node.kind.name}`)
      end
      if not panel.moving[node] then
        for name, channel in node.channels do
          local target = if name == 'elevation' then node.liftTarget else channel.target
          expect.truthy(
            channel.value == target and channel.velocity == 0,
            `{after}: the {name} of a resting node rests`
          )
        end
        expect.equal(node.lift, node.liftTarget, `{after}: the lift of a resting node`)
      end
    end
    for _ = 1, 12 do
      local x = (random(1200) - 100) / 1000 * panel.width
      local y = (random(1200) - 100) / 1000 * panel.height
      expect.equal(input.deepest(panel, x, y), deepest(panel, x, y), `{after}: the node at a point`)
    end
  end
end

test('placement, motion, and hit tests agree with the work done in full after any change', function()
  local state = fixture.boot {
    width = 0.3,
    height = 0.25,
    standard = true,
    setup = function(service: uiHost.Service, owner: any): ()
      service:registerKind(owner, {
        name = 'test/raised',
        layout = {
          kind = 'container',
          style = function(): any
            return { width = 0.05, height = 0.02 }
          end,
        },
        elevation = function(props: uiHost.Props): number
          return props.height
        end,
      })
      service:registerKind(owner, { name = 'test/fading', motion = { enter = 'fade', exit = 'fade' } })
    end,
  }
  local c = assert(state.components)
  local rows, label, shown, text, height = 12, 'Row', true, 'text', 0.001
  local function element(): any
    local list: { any } = {}
    for index = 1, rows do
      list[index] = c.Button { key = `row{index}`, label = `{label} {index}` }
    end
    return c.Panel {
      title = 'Title',
      c.Body {
        key = 'body',
        c.ScrollView { key = 'view', height = 0.1, c.Column { key = 'list', list } },
        if shown
          then uiHost.element('test/fading', { key = 'fading', c.Button { key = 'extra', label = 'Extra' } })
          else nil,
        uiHost.element('test/raised', { key = 'raised', height = height }),
        c.TextField { key = 'field', value = text, onChange = function(): () end },
      },
    }
  end
  fixture.show(state, element())
  local controls = state.fixture
  controls:tracked('right', true)
  local function node(): any
    local names = { 'body/view/list/row1/face', 'body/view/list/row2/face', 'body/fading/extra/face', 'body/field' }
    return state.panel:find(names[random(#names)])
  end
  local actions: { { read name: string, read run: () -> () } } = {
    {
      name = 'a ray on a control',
      run = function(): ()
        local target = node()
        if target then
          controls:aim(fixture.nodeGeometry(target), 0.5, 0.5, 'right')
        end
      end,
    },
    {
      name = 'a ray away',
      run = function(): ()
        controls:pose('right', lovr.math.newMat4():translate(5, 0, 0):rotate(-math.pi / 2, 0, 1, 0))
      end,
    },
    {
      name = 'a trigger',
      run = function(): ()
        controls:button('right', 'trigger', random(2) == 1)
      end,
    },
    {
      name = 'a scroll',
      run = function(): ()
        assert(state.panel:find 'body/view'):scrollTo(random(200) / 1000)
      end,
    },
    {
      name = 'other content',
      run = function(): ()
        rows, shown, label = random(16), random(2) == 1, if random(2) == 1 then 'Row' else 'A much longer label'
        text, height = string.rep('x', random(6)), random(5) / 1000
        fixture.show(state, element())
      end,
    },
    {
      name = 'another elevation',
      run = function(): ()
        height = random(5) / 1000
        fixture.show(state, element())
      end,
    },
    {
      name = 'another size',
      run = function(): ()
        state.panel:setSize(0.2 + random(200) / 1000, 0.15 + random(200) / 1000)
      end,
    },
    {
      name = 'an animation',
      run = function(): ()
        local target = node()
        if target then
          target:animate('progress', random(100) / 100)
        end
      end,
    },
    {
      name = 'another text scale',
      run = function(): ()
        state.service:setAccessibility { textScale = 0.8 + random(8) / 10 }
      end,
    },
    {
      name = 'a hidden or shown panel',
      run = function(): ()
        state.panel:setVisible(random(4) > 1)
      end,
    },
    { name = 'a still frame', run = function(): () end },
  }
  for _ = 1, 250 do
    local action = actions[random(#actions)]
    action.run()
    controls:step(1 / 90)
    controls:draw()
    -- A panel that does not draw is placed by its next frame.
    for panel in panels do
      place(panel)
    end
    check(action.name)
  end
  controls:close()
end)

test('a panel that nobody touches moves no node', function()
  table.clear(panels)
  local state = fixture.boot { width = 0.3, height = 0.2, standard = true }
  local c = assert(state.components)
  fixture.show(state, c.Panel { c.Body { key = 'body', c.Button { key = 'one', label = 'One' } } })
  local record = assert(next(panels), 'the host places the panel')
  local face = assert(state.panel:find 'body/one/face')
  for _ = 1, 60 do
    state.fixture:step(1 / 90)
  end
  expect.equal(next(record.moving), nil, 'every node rests')
  expect.falsy(record.unplaced, 'and placement waits for a change')
  state.fixture:aim(fixture.nodeGeometry(face), 0.5, 0.5, 'right')
  state.fixture:tracked('right', true)
  local lifted = 0
  for _ = 1, 5 do
    state.fixture:step(1 / 90)
    lifted = math.max(lifted, face:channel 'elevation')
  end
  expect.truthy(next(record.moving) ~= nil and lifted > 0, 'hover raises the control')
  for _ = 1, 90 do
    state.fixture:step(1 / 90)
  end
  expect.equal(next(record.moving), nil, 'which then rests again')
  expect.truthy(face:channel 'elevation' > 0, 'raised')
  state.fixture:close()
end)

return test
