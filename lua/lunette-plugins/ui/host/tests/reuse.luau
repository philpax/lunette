-- Covers what the host keeps from one frame to the next. A long run of random changes to a panel is compared after every
-- frame with the work done in full: every node's placement, the channels at rest, what a hit test finds, and the packed
-- drawing with what reached the pass.
local testing = require '@testing'
local fixture = require '@testing/ui-host'
local layout = require '../private/layout'
local input = require '../private/input'
local records = require '../private/records'
local pack = require '../private/rendering/pack'
local renderer = require '../private/rendering/renderer'
local shader = require '../private/rendering/shader'
local uiHost = require '@lunette-contracts/ui-host'
local themeContract = require '@lunette-contracts/theme'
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

-- What packed each panel, and the drawing that the last frame drew for it, with the draw calls that it recorded.
type Packing = { env: any, visuals: any, glyphs: any, epoch: number? }
type Drawn = { packed: pack.Packed, sent: { { any } }, markers: boolean }
local packings: { [records.Panel]: Packing } = {}
local drawn: { [records.Panel]: Drawn } = {}
local packs = 0
local run, draw = pack.run, renderer.draw
pack.run = function(panel: records.Panel, env: any, visuals: any, glyphs: any, into: pack.Packed?, epoch: number?): any
  packs += 1
  packings[panel] = { env = env, visuals = visuals, glyphs = glyphs, epoch = epoch }
  return run(panel, env, visuals, glyphs, into, epoch)
end
-- How many panels had only some nodes placed and packed again.
local patches = 0
local refresh = pack.refresh
pack.refresh = function(...: any): boolean
  local before = packs
  local wrote = refresh(...)
  patches += if wrote and packs == before then 1 else 0
  return wrote
end
local calls: { { any } } = {}
renderer.draw = function(resources: any, pass: any, panel: records.Panel, packed: pack.Packed, ...: any): ()
  local first = #calls
  draw(resources, pass, panel, packed, ...)
  drawn[panel] =
    { packed = packed, sent = table.move(calls, first + 1, #calls, 1, {}), markers = packed.count > packed.own }
end

-- Draws frames until the panel's text is complete. The glyph atlas generates on threads of its own, and a panel packs on
-- every frame until it has them all, which would hide a change that does not have it pack.
local function settle(state: fixture.State, panel: records.Panel): ()
  for _ = 1, 20000 do
    state.fixture:step(1 / 90)
    state.fixture:draw()
    local last = drawn[panel]
    if last and last.packed.basis and not last.packed.basis.passing then
      return
    end
  end
  error 'the glyphs of the panel are never complete'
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

local function equalValues(actual: any, wanted: any, what: string): ()
  if type(actual) ~= 'table' or type(wanted) ~= 'table' then
    expect.equal(actual, wanted, what)
    return
  end
  for name, value in wanted do
    equalValues(actual[name], value, `{what} {tostring(name)}`)
  end
  for name in actual do
    expect.truthy(wanted[name] ~= nil, `{what} has no {tostring(name)}`)
  end
end

-- The instance data that the last frame's draws sent from the block, in order and without the padding of a batch.
local function sent(last: Drawn, block: string, total: number, slots: number, batch: number): { number }
  local result: { number } = {}
  for _, call in last.sent do
    if call[1] == 'send' and call[2] == block and #result < total * slots * 4 then
      local count = math.min(batch * slots * 4, total * slots * 4 - #result)
      table.move(call[3][1], 1, count, #result + 1, result)
    end
  end
  return result
end

local function checkDrawing(panel: records.Panel, last: Drawn, after: string): ()
  local packing = packings[panel]
  local packed = last.packed
  local fresh = run(panel, packing.env, packing.visuals, packing.glyphs, nil, packing.epoch)
  expect.equal(packed.own, fresh.own, `{after}: the boxes of {panel.name}`)
  local length = fresh.own * shader.SLOTS * 4
  for index = 1, length do
    if packed.boxes[index] ~= fresh.boxes[index] then
      expect.equal(packed.boxes[index], fresh.boxes[index], `{after}: value {index} of the boxes of {panel.name}`)
    end
  end
  equalValues(packed.glyphCounts, fresh.glyphCounts, `{after}: the glyphs of {panel.name}`)
  for page, count in fresh.glyphCounts do
    for index = 1, count * shader.GLYPH_SLOTS * 4 do
      if packed.glyphs[page][index] ~= fresh.glyphs[page][index] then
        expect.equal(packed.glyphs[page][index], fresh.glyphs[page][index], `{after}: value {index} of page {page}`)
      end
    end
  end
  for _, list in { 'images', 'volumes' } do
    local kept: { any }, wanted: { any } = (packed :: any)[list], (fresh :: any)[list]
    expect.equal(#kept, #wanted, `{after}: the {list} of {panel.name}`)
    for index, run in wanted do
      for _, name in { 'source', 'primitive', 'kind', 'opacity', 'x', 'y', 'z', 'width', 'height' } do
        expect.equal(kept[index][name], run[name], `{after}: the {name} of one of the {list}`)
      end
      for _, name in { 'clip', 'tint' } do
        equalValues(kept[index][name] or {}, run[name] or {}, `{after}: the {name} of one of the {list}`)
      end
    end
  end
  local boxes = sent(last, 'Boxes', packed.own, shader.SLOTS, shader.BATCH)
  expect.equal(#boxes, length, `{after}: the boxes of {panel.name} reach the pass`)
  for index, value in boxes do
    -- The recorder holds what a buffer does, which is single precision.
    if math.abs(value - fresh.boxes[index]) > 1e-3 * math.max(1, math.abs(value)) then
      expect.near(value, fresh.boxes[index], 1e-3, `{after}: value {index} that reached the pass`)
    end
  end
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
      -- An image and a volume that hover lifts, with a control in front of them.
      local texture = owner:resource(owner, function(): (Texture, () -> ())
        local made = lovr.graphics.newTexture(1, 1)
        return made, function(): ()
          made:release()
        end
      end)
      service:registerKind(owner, {
        name = 'test/picture',
        layout = {
          kind = 'container',
          style = function(): any
            return { width = 0.08, height = 0.03 }
          end,
        },
        interactive = function(): boolean
          return true
        end,
        response = { lift = true },
        visuals = { 'test/picture' },
      })
      service:registerVisual(owner, 'test/picture', function(node: uiHost.Node, draw: uiHost.Draw): ()
        draw:box(nil, { fill = node.theme.colors.raised })
        draw:image(nil, { source = { kind = 'texture', texture = texture } })
        draw:volume(nil, { depth = 0.01, draw = function(): () end })
      end)
    end,
  }
  local c = assert(state.components)
  local theme = assert(assert(state.fixture.session):observe(themeContract.capability).context)
  -- The first content has every character that a later one shows.
  local rows, label, shown, text, height = 16, 'Row A much longer label', true, 'text', 0.001
  local function element(): any
    local list: { any } = {}
    for index = 1, rows do
      list[index] = c.Button { key = `row{index}`, label = `{label} {index}` }
    end
    return c.Panel {
      title = 'Title',
      c.Body {
        key = 'body',
        uiHost.element('test/picture', { key = 'picture', c.Button { key = 'over', label = 'Over' } }),
        c.ScrollView { key = 'view', height = 0.1, c.Column { key = 'list', list } },
        if shown
          then uiHost.element('test/fading', { key = 'fading', c.Button { key = 'extra', label = 'Extra' } })
          else nil,
        uiHost.element('test/raised', { key = 'raised', height = height }),
        c.TextField { key = 'field', value = text, onChange = function(): () end },
      },
    }
  end
  table.clear(panels)
  fixture.show(state, element())
  local controls = state.fixture
  settle(state, assert(next(panels), 'the host places the panel'))
  controls:tracked('right', true)
  local function node(): any
    local names = {
      'body/picture',
      'body/picture/over/face',
      'body/view/list/row1/face',
      'body/view/list/row2/face',
      'body/fading/extra/face',
      'body/field',
    }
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
    {
      name = 'another opacity',
      run = function(): ()
        state.panel:setOpacity(0.4 + random(60) / 100)
      end,
    },
    {
      name = 'another curve',
      run = function(): ()
        state.panel:setCurve(random(4) / 2, random(3) / 2)
      end,
    },
    {
      name = 'another theme',
      run = function(): ()
        theme:require(themeContract.capability):setMode(if random(2) == 1 then 'light' else 'dark')
      end,
    },
    { name = 'a still frame', run = function(): () end },
  }
  local kept = 0
  patches = 0
  for _ = 1, 400 do
    -- Half of the changes meet a panel at rest, whose drawing only that change can end.
    if random(2) == 1 then
      for _ = 1, 3 do
        controls:step(1)
      end
      controls:draw()
    end
    local action = actions[random(#actions)]
    action.run()
    controls:step(1 / 90)
    table.clear(drawn)
    calls = state.fixture.native.events.draw :: any
    packs = 0
    local before = patches
    controls:draw()
    if packs == 0 and patches == before and next(drawn) then
      kept += 1
    end
    for panel, last in drawn do
      checkDrawing(panel, last, action.name)
    end
    -- A panel that does not draw is placed by its next frame.
    for panel in panels do
      place(panel)
    end
    check(action.name)
  end
  expect.truthy(kept > 20, `enough frames draw what an earlier one packed: {kept}`)
  expect.truthy(patches > 50, `enough frames pack only the nodes that changed: {patches}`)
  controls:close()
end)

test('a panel that nobody touches moves no node and packs nothing', function()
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
  settle(state, record)
  packs = 0
  for _ = 1, 10 do
    state.fixture:step(1 / 90)
    state.fixture:draw()
  end
  expect.equal(packs, 0, 'a still panel draws what it packed before')
  -- An atlas that clears a page advances its epoch, and moves the glyphs that it places again.
  local begin = renderer.beginFrame
  renderer.beginFrame = function(resources: any): ()
    begin(resources)
    resources.epoch += 1
  end
  state.fixture:draw()
  renderer.beginFrame = begin
  expect.equal(packs, 1, 'which another epoch of the atlas ends')
  state.fixture:draw()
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
  state.fixture:draw()
  packs, patches = 0, 0
  for _ = 1, 5 do
    state.fixture:step(1 / 90)
    state.fixture:draw()
  end
  expect.equal(packs + patches, 0, 'and packs nothing once it rests')
  state.fixture:close()
end)

test('a fingertip marker reaches the pass on its own frame and leaves the kept drawing alone', function()
  table.clear(panels)
  local state = fixture.boot { width = 0.3, height = 0.2 }
  fixture.show(state, uiHost.element('box', { key = 'plain', style = { width = 0.3, height = 0.2 } }))
  local record = assert(next(panels), 'the host places the panel')
  settle(state, record)
  local events = state.fixture.native.events
  local headset = lovr.headset :: any
  headset.getSkeleton = function(device: string): { { number } }?
    return if device == 'hand/right' and events.pokePoses['hand/right/poke'] then {} else nil
  end
  local function boxes(x: number?): (number, number)
    events.pokePoses['hand/right/poke'] = if x then state.panel:pose():mul(vector.pack(x, 0, 0.02)) else nil
    -- The fingertip enters on one frame and has its marker on the next.
    state.fixture:step(1 / 90)
    state.fixture:step(1 / 90)
    calls = events.draw :: any
    state.fixture:draw()
    local last = drawn[record]
    local values = sent(last, 'Boxes', last.packed.count, shader.SLOTS, shader.BATCH)
    local at = last.packed.own * shader.SLOTS * 4
    return last.packed.count, values[at + 1]
  end
  state.fixture:tracked('right', true)
  local own = boxes()
  packs = 0
  local count, first = boxes(0.02)
  expect.equal(count, own + 1, 'the marker is one more box')
  local later, second = boxes(0.05)
  expect.equal(later, own + 1, 'and stays one')
  expect.near(second - first, 0.03, 1e-4, 'which follows the fingertip')
  expect.equal(boxes(), own, 'and goes with it')
  expect.equal(packs, 0, 'while the panel keeps its drawing')
  headset.getSkeleton = nil
  state.fixture:close()
end)

return test
