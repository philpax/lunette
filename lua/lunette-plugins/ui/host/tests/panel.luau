local testing = require '@testing'
local panels = require '../private/panel'
local input = require '../private/input'
local motion = require '../private/motion'
local presentation = require '../private/presentation'
local fixture = require '@testing/ui-host'
local curved = require '@lunette-plugins/graphics/curved-surface'
local expect = testing.expect
local test = testing.suite()

-- The workspace frame the panels in `made` are posed in.
local workspace = lovr.math.newMat4()

local function made(): (any, any, any, any, () -> (number, number))
  local releases, unmounts = 0, 0
  local record
  local provider = {
    env = {
      protect = function(_label: string, run: () -> ()): boolean
        run()
        return true
      end,
      workspaceFrame = function(): Mat4
        return lovr.math.mat4(workspace)
      end,
    },
    router = input.new(),
    offer = function() end,
    release = function()
      releases += 1
    end,
    changed = function() end,
    cancelContent = function() end,
    follow = function(): boolean
      return false
    end,
    withdraw = function() end,
    visibilityChanged = function(changed: any): ()
      changed.sync()
    end,
  }
  local handle, surface
  record, handle, surface = panels.new(provider, {}, { name = 'liveness', width = 0.2, height = 0.1 })
  handle.root:bind {
    render = function() end,
    unmount = function()
      unmounts += 1
      expect.truthy(handle.dead, 'the public handle is dead before foreign cleanup')
      expect.truthy(surface.dead, 'the surface is dead before foreign cleanup')
      panels.destroy(provider, record)
    end,
  }
  return provider, record, handle, surface, function(): (number, number)
    return releases, unmounts
  end
end

test('private and public panel destruction publish liveness and clean up only once', function()
  for _, public in { false, true } do
    local provider, record, handle, surface, counts = made()
    if public then
      handle:destroy()
    else
      panels.destroy(provider, record)
    end
    expect.truthy(handle.dead, 'every destruction path publishes handle liveness')
    expect.truthy(surface.dead, 'every destruction path publishes surface liveness')
    handle:destroy()
    panels.destroy(provider, record)
    local releases, unmounts = counts()
    expect.equal(releases, 1, 'one release')
    expect.equal(unmounts, 1, 'one unmount even when it destroys reentrantly')
  end
end)

test('host shutdown marks retained public handles and surfaces dead', function()
  local state = fixture.boot { width = 0.2, height = 0.1 }
  local surface = fixture.surface(state)
  state.fixture:close()
  expect.truthy(state.panel.dead, 'the public handle observes shutdown')
  expect.truthy(surface.dead, 'the offered surface observes shutdown')
end)

test('internal fade destruction publishes surface liveness without a public handle', function()
  local provider, _, _, _, counts = made()
  local record = panels.record(provider, 'overlay', {}, 'fixed', 0.2, 0.1, nil)
  local surface = panels.surface(provider, record, nil)
  record.closing = true
  panels.destroy(provider, record)
  expect.truthy(surface.dead, 'internal destruction synchronizes the surface')
  panels.destroy(provider, record)
  local releases = counts()
  expect.equal(releases, 1, 'internal cleanup is idempotent')
end)

test('a hidden panel publishes a hidden surface, and a destroyed one a closed surface', function()
  local provider, record, handle, surface = made()
  expect.falsy(surface.hidden, 'a shown panel is not hidden')
  handle:setVisible(false)
  expect.truthy(surface.dead and surface.hidden, 'a hidden panel is dead to picking and hidden')
  handle:setVisible(true)
  expect.falsy(surface.dead or surface.hidden, 'showing it again revives the surface')
  handle:setVisible(false)
  panels.destroy(provider, record)
  expect.truthy(surface.dead, 'a destroyed panel is dead')
  expect.falsy(surface.hidden, 'and closed rather than hidden')
end)

test('a panel and the actions of its kinds answer the surface it offers until it is destroyed', function()
  local seen: { any } = {}
  local probe: any
  local state = fixture.boot {
    width = 0.2,
    height = 0.1,
    setup = function(service: any, owner: any): ()
      probe = service:registerKind(owner, {
        name = 'test/surface-probe',
        layout = { kind = 'container' },
        expand = function(_props: any, _children: any, _state: any, act: any): any
          seen[#seen + 1] = act.surface()
          return nil
        end,
      })
    end,
  }
  local surface = fixture.surface(state)
  expect.equal(state.panel:surface(), surface, 'the handle answers the surface it offers')
  fixture.show(state, probe {})
  expect.truthy(#seen > 0, 'the kind expands')
  expect.equal(seen[#seen], surface, "the kind's actions answer the panel's surface")
  state.panel:destroy()
  expect.equal(state.panel:surface(), nil, 'a destroyed panel answers none')
  state.fixture:close()
end)

local function hits(surface: any): boolean
  return surface:raycast(vector.pack(0, 0, 1), vector.pack(0, 0, -1)) ~= nil
end

test('an owner opacity fades the panel and gates its input', function()
  local _, record, handle, surface = made()
  expect.truthy(hits(surface), 'an opaque panel takes rays')
  handle:setOpacity(0)
  expect.truthy(surface.dead, 'a panel fading out withdraws its surface at once')
  expect.falsy(hits(surface), 'a panel fading out takes no rays at once')
  expect.equal(record.opacity.value, 1, 'the opacity animates rather than jumping')
  motion.panel(record, 1, 0.1)
  expect.near(record.opacity.value, 0, 1e-6, 'the fade settles')
  handle:setOpacity(1)
  expect.falsy(hits(surface), 'a transparent panel fading in is not yet pressable')
  motion.panel(record, 1, 0.1)
  record.sync()
  expect.falsy(surface.dead, 'the surface returns once the panel is opaque again')
  expect.truthy(hits(surface), 'an opaque panel takes rays again')
end)

test('an owner opacity is a number from 0 to 1', function()
  local _, _, handle = made()
  for _, bad in { -0.1, 1.5, 0 / 0, 'half' :: any } do
    expect.falsy(pcall(handle.setOpacity, handle, bad), `{tostring(bad)} is refused`)
  end
end)

test('a size from a two-handed grab scales the panel, and hits follow the scale', function()
  local _, record, _, surface = made()
  surface:setSize(0.4)
  expect.near(record.scale, 2, 1e-9, 'twice the width is twice the scale factor')
  expect.near(surface.width, 0.4, 1e-9, 'the surface reports the scaled width')
  expect.near(surface.height, 0.2, 1e-9, 'and keeps the proportions')
  expect.near(record.width, 0.2, 1e-9, 'layout keeps its unscaled width')
  local u, v, distance = surface:raycast(vector.pack(0.15, 0, 1), vector.pack(0, 0, -1))
  assert(u and v and distance, 'a ray beyond the unscaled edge but inside the scaled one hits')
  expect.near(u, 0.175, 1e-6, 'panel coordinates stay unscaled')
  expect.near(distance, 1, 1e-6, 'the distance is in world metres')
  surface:setSize(0)
  expect.near(record.scale, 2, 1e-9, 'a size of zero is ignored')
end)

test('an anchored resize keeps the opposite corner of a panel in place, at once and at any scale', function()
  local _, record, handle, surface = made()
  surface:setSize(0.4)
  handle:setCurve(0.8, 0.3)
  handle:setPose(lovr.math.newMat4():translate(0.2, 1.3, -1):rotate(0.5, 0, 1, 0))
  local function corner(): vector
    local shape = curved.surface(surface.width, surface.height, surface.curve, surface.curveAxis)
    local x, y, z = curved.point(shape, shape.width, shape.height)
    return vector.pack(surface.pose:mul(x, y, z))
  end
  local still = corner()
  local start = { surface.pose:unpack(true) }
  local anchor = {
    pose = lovr.math.newMat4(surface.pose),
    width = surface.width,
    height = surface.height,
    curve = surface.curve,
    axis = surface.curveAxis,
    edges = { horizontal = 'left', vertical = 'top' },
  }
  for _, size in { { 0.31, 0.12 }, { 0.07, 0.04 }, { 0.5, 0.45 } } do
    surface:setContentSize(size[1], size[2], nil, anchor)
    expect.near(surface.width, size[1] * record.scale, 1e-9, 'the panel takes the size at its scale')
    expect.near(vector.magnitude(corner() - still), 0, 1e-6, 'the bottom-right corner stays')
  end
  surface:setContentSize(0.2, 0.1, nil, anchor)
  for index, element in { surface.pose:unpack(true) } do
    expect.equal(element, start[index], 'the size at the start has the pose at the start')
  end
  surface:setContentSize(0.3, 0.1)
  for index, element in { surface.pose:unpack(true) } do
    expect.equal(element, start[index], 'a size without an anchor leaves the pose')
  end
end)

test('a resize reflows the layout into the new size at the scale the panel keeps', function()
  local uiHost = require '@lunette-contracts/ui-host'
  local state = fixture.boot {
    size = 'content',
    setup = function(service: uiHost.Service, owner: any)
      fixture.registerKinds(service, owner, {})
    end,
  }
  fixture.show(
    state,
    uiHost.element('test/column', {
      padding = 0.01,
      uiHost.element('test/column', {
        key = 'inner',
        uiHost.element('test/leaf', { width = 0.04, height = 0.02 }),
      }),
    })
  )
  local surface = fixture.surface(state)
  expect.near(surface.contentWidth, 0.06, 1e-6, 'a content-sized panel measures its content')
  local measured = surface.width
  surface:setSize(measured * 2)
  expect.near(surface.contentWidth, 0.06, 1e-6, 'a scale keeps the layout size')
  surface:setContentSize(0.3, 0.2)
  state.fixture:step()
  local width, height = state.panel:size()
  expect.near(width, 0.3, 1e-6, 'the layout takes the new width')
  expect.near(height, 0.2, 1e-6, 'the layout takes the new height')
  expect.near(surface.width, 0.6, 1e-6, 'the scale is kept, so the panel grows in metres')
  expect.near(surface.contentWidth, 0.3, 1e-6, 'the content size is the layout size')
  local inner = assert(state.panel:find 'inner'):panelBounds()
  expect.near(inner.width, 0.28, 1e-6, 'the content reflows into the new width within its padding')
  surface:setContentSize(0.2, 0.1, 0.8)
  state.fixture:step()
  expect.near(surface.width, 0.8, 1e-6, 'a width in metres sets the scale of the new size')
  expect.falsy(surface.resizing, 'a toolkit panel resizes at once')
  local limits = surface:contentLimits()
  expect.falsy(limits.whole, 'layout units are not whole')
  state.fixture:close()
end)

test('a panel is posed in the workspace frame, so a runtime ray hits it where the frame carries it', function()
  local _, _, _, surface = made()
  workspace:set(lovr.math.mat4():translate(2, 0, 0):rotate(math.pi / 2, 0, 1, 0))
  expect.falsy(hits(surface), 'the frame has carried the panel away from the runtime origin')
  local u, v, distance = surface:raycast(vector.pack(3, 0, 0), vector.pack(-1, 0, 0))
  workspace:set(lovr.math.mat4())
  assert(u and v and distance, 'a ray towards where the frame carries the panel hits it')
  expect.near(u, 0.1, 1e-6, 'it hits the centre across')
  expect.near(v, 0.05, 1e-6, 'and down')
  expect.near(distance, 1, 1e-6, 'the frame is rigid, so the distance is the runtime distance')
end)

test('a panel publishes its curve, locks, and properties, and only commits notify', function()
  local state = fixture.boot { width = 0.3, height = 0.2 }
  local uiHost = require '@lunette-contracts/ui-host'
  local changes: { string } = {}
  state.service:onPropertiesChanged(state.owner, {
    run = function(changed: uiHost.Panel)
      table.insert(changes, changed.name)
    end,
  })
  local panel = state.panel
  expect.equal(panel:curve(), 0, 'flat by default')
  panel:setCurve(0.5, 0.25, false)
  expect.near(panel:curve(), 0.5, 1e-9, 'a preview applies the curve')
  expect.near(panel:curveAxis(), 0.25, 1e-9, 'the axis applies')
  expect.equal(#changes, 0, 'a preview does not notify')
  panel:setCurve(0.5, 0.25, true)
  expect.equal(#changes, 1, 'a commit notifies even for the same value')
  panel:setTransformLocked(true)
  expect.truthy(panel:transformLocked(), 'the transform lock applies')
  expect.truthy(fixture.surface(state).transformLocked, 'the surface publishes the transform lock')
  expect.equal(#changes, 2, 'the transform toggle notifies')
  panel:setLocked(true)
  expect.truthy(panel:locked(), 'the input lock applies')
  expect.falsy(fixture.surface(state).locked, 'the input lock stays off the surface')
  expect.equal(#changes, 3, 'the input toggle notifies')
  local properties = panel:properties()
  expect.near(properties.curve, 0.5, 1e-9, 'the shared value curve')
  expect.near(properties.curveAxis, 0.25, 1e-9, 'the shared value axis')
  expect.truthy(properties.inputLocked, 'the shared value input lock')
  expect.truthy(properties.transformLocked, 'the shared value transform lock')
  state.fixture:close()
end)

test('a toolkit panel normalises its curve axis', function()
  local state = fixture.boot { width = 0.3, height = 0.2 }
  state.panel:setCurve(0.5, 5, false)
  expect.near(state.panel:curveAxis(), 5 - 2 * math.pi, 1e-9, 'setCurve normalises the axis')
  state.panel:setCurve(0.5, -math.pi, false)
  expect.near(state.panel:curveAxis(), math.pi, 1e-9, 'a half turn from below normalises too')
  state.fixture:close()
end)

test('the bend read clamps at the shared half-turn limit', function()
  local state = fixture.boot { width = 0.3, height = 0.2 }
  local uiHost = require '@lunette-contracts/ui-host'
  local seen: uiHost.Bend? = nil
  state.service:registerKind(state.owner, {
    name = 'test/bend',
    expand = function(
      _props: uiHost.Props,
      _children: { read [number]: uiHost.Element },
      _state: { read [string]: any },
      act: uiHost.Actions
    ): uiHost.Child
      act.setCurve(100, 0, false)
      seen = act.bend()
      return nil
    end,
  })
  fixture.show(state, uiHost.element 'test/bend')
  local bend = assert(seen)
  expect.near(bend.curve, 2 * math.pi / 0.3, 1e-6, 'the width wraps one circumference')
  expect.near(state.panel:curve(), 100, 1e-9, 'the panel keeps the asked-for curve')
  state.fixture:close()
end)

test('a transform-locked toolkit panel refuses a grab and resize but its owner can pose and size', function()
  local state = fixture.boot { width = 0.3, height = 0.2 }
  local interaction = require '@lunette-contracts/interaction'
  local observed = assert(state.fixture.session):observe(interaction.capability)
  local pointer = assert(observed.service):newPointer(assert(observed.context))
  local surface = fixture.surface(state)
  local geometry = fixture.geometry(state)
  local px, py, pz = geometry.pose:mul(0, 0, 1)
  local frame = {
    origin = vector.pack(px, py, pz),
    direction = vector.pack(0, 0, -1),
    pose = lovr.math.newMat4(),
    buttons = {},
    grip = true,
  }
  pointer:update(frame, { surface })
  expect.equal(pointer.session and pointer.session.target.surface, surface, 'an unlocked panel is grabbable')
  local released = table.clone(frame)
  released.grip = false
  pointer:update(released, { surface })
  expect.equal(pointer.session, nil, 'releasing the grip ends the grab')
  state.panel:setTransformLocked(true)
  pointer:update(frame, { surface })
  expect.falsy(pointer.session, 'the transform lock refuses a grip')
  local target = observed.service:targetFor(surface)
  expect.equal(observed.service:begin(observed.context, { target = target }), nil, 'a direct session is refused too')
  local width = state.panel:size()
  state.panel:setSize(state.panel:size() + 0.1, nil)
  expect.near(select(1, state.panel:size()), width + 0.1, 1e-9, 'the owner can still size the panel')
  state.panel:setPose(lovr.math.newMat4():translate(0, 1.4, -1))
  expect.truthy(state.panel:pose(), 'the owner can still pose the panel')
  state.fixture:close()
end)

test('a panel arrival reaches the added listener with its options', function()
  local state = fixture.boot { width = 0.3, height = 0.2 }
  local uiHost = require '@lunette-contracts/ui-host'
  local arrived: { string } = {}
  local options: { uiHost.PanelOptions } = {}
  state.service:onPanelAdded(state.owner, {
    run = function(panel: uiHost.Panel, given: uiHost.PanelOptions)
      table.insert(arrived, panel.name)
      table.insert(options, given)
    end,
  })
  local made = state.service:newPanel(state.owner, { name = 'late', width = 0.2, height = 0.1 })
  expect.equal(arrived[1], 'late', 'the arrival is announced')
  expect.equal(options[1].width, 0.2, 'the creation options travel with it')
  local entries = state.service:panels()
  expect.equal(#entries, 2, 'the live top-level panels')
  local found = false
  for _, entry in entries do
    if entry.panel == made then
      found = true
    end
  end
  expect.truthy(found, 'the late panel is enumerated')
  made:destroy()
  state.fixture:close()
end)

test('a control inside a scroll view does not claim the scroll drag', function()
  local state = fixture.boot { standard = true, width = 0.4, height = 0.25 }
  local c = assert(state.components)
  fixture.show(
    state,
    c.Panel {
      c.Body {
        key = 'body',
        c.ScrollView {
          key = 'list',
          height = 0.15,
          c.Button { key = 'row', label = 'Row', onActivate = function() end },
        },
      },
    }
  )
  local surface = fixture.surface(state)
  local row = assert(state.service:findByRole('button', 'Row')):panelBounds()
  expect.falsy(
    surface:triggerDrags(row.x + row.width / 2, row.y + row.height / 2),
    'a button inside a scroll view does not start the scroll drag'
  )
  local scroll = assert(state.panel:find 'body/list'):panelBounds()
  expect.truthy(
    surface:triggerDrags(scroll.x + scroll.width / 2, scroll.y + scroll.height - 0.005),
    'the scroll view background starts its drag'
  )
  state.fixture:close()
end)

test('a laser trigger press on a slider drags it even with the trigger lock on', function()
  local state = fixture.boot { standard = true, triggerLock = true, width = 0.4, height = 0.25 }
  local c = assert(state.components)
  local values: { number } = {}
  fixture.show(
    state,
    c.Panel {
      c.Body {
        key = 'body',
        c.Slider {
          key = 'level',
          label = 'Level',
          value = 0.5,
          onChange = function(value: number)
            table.insert(values, value)
          end,
        },
      },
    }
  )
  local track = assert(state.panel:find 'body/level/track')
  local bounds = track:panelBounds()
  local geometry = fixture.geometry(state)
  local runner = state.fixture
  runner:aim(geometry, bounds.x + bounds.width * 0.5, bounds.y + bounds.height / 2)
  runner:step()
  runner:step()
  runner:button('right', 'trigger', true)
  runner:step()
  local pressed = values[#values]
  -- A small move stays inside the trigger lock's unlock thresholds, so a held ray would not reach the slider.
  runner:aim(geometry, bounds.x + bounds.width * 0.55, bounds.y + bounds.height / 2)
  runner:step()
  expect.truthy(values[#values] > pressed, 'the slider follows the held trigger')
  runner:button('right', 'trigger', false)
  runner:step()
  state.fixture:close()
end)

test('a surface answers whether a press begins a drag on a control', function()
  local state = fixture.boot { standard = true, width = 0.4, height = 0.25 }
  local c = assert(state.components)
  fixture.show(
    state,
    c.Panel {
      c.Body {
        key = 'body',
        c.Slider { key = 'level', label = 'Level', value = 0.5 },
        c.Angle { key = 'turn', label = 'Turn', value = 0, snap = 22.5 },
      },
    }
  )
  local surface = fixture.surface(state)
  local slider = assert(state.panel:find 'body/level/track'):panelBounds()
  expect.truthy(
    surface:triggerDrags(slider.x + slider.width / 2, slider.y + slider.height / 2),
    'a slider track begins a drag'
  )
  local angle = assert(state.panel:find 'body/turn/track'):panelBounds()
  expect.truthy(
    surface:triggerDrags(angle.x + angle.width / 2, angle.y + angle.height / 2),
    'an angle dial begins a drag'
  )
  local label = assert(state.panel:find 'body/level/heading/label'):panelBounds()
  expect.falsy(surface:triggerDrags(label.x + label.width / 2, label.y + label.height / 2), 'a label does not')
  state.fixture:close()
end)

test('an attached panel hangs below a flat target, flush with its bottom edge', function()
  local state = fixture.boot { width = 0.3, height = 0.2 }
  local target: any = {
    dead = false,
    pose = lovr.math.newMat4():translate(0, 1, -1),
    width = 0.4,
    height = 0.3,
  }
  local title =
    state.service:newPanel(state.owner, { name = 'titlebar', presentation = 'attach', target = target, height = 0.04 })
  state.fixture:step()
  local _, height = title:size()
  local x, y, z = title:pose():getPosition()
  local lift = state.service:theme().elevation.contentOffset
  expect.near(x, 0, 1e-6, 'centred under the target')
  expect.near(y, 1 - target.height / 2 - height / 2, 1e-6, 'the top edge meets the bottom edge')
  expect.near(z, -1 + lift, 1e-6, 'in front of the target by the content offset')
  title:destroy()
  state.fixture:close()
end)

test('an attached panel that its owner scales stays as wide as its target and flush with its bottom edge', function()
  local state = fixture.boot { width = 0.3, height = 0.2 }
  local target: any = {
    dead = false,
    pose = lovr.math.newMat4():translate(0, 1, -1),
    width = 0.4,
    height = 0.3,
  }
  local title =
    state.service:newPanel(state.owner, { name = 'titlebar', presentation = 'attach', target = target, height = 0.04 })
  title:setScale(2)
  state.fixture:step()
  local surface = assert(title:surface())
  expect.near(assert(surface.width), 0.4, 1e-6, 'the width of the target')
  expect.near(assert(surface.height), 0.08, 1e-6, 'and twice the height')
  expect.near((title:size()), 0.2, 1e-6, 'so its layout is half as wide')
  local _, y = title:pose():getPosition()
  expect.near(y, 1 - 0.15 - 0.04, 1e-6, 'the top edge meets the bottom edge')
  for _, wrong in { 0, -1, math.huge, 0 / 0 } do
    expect.raises(function(): ()
      title:setScale(wrong)
    end, 'positive finite factor')
  end
  expect.raises(function(): ()
    state.panel:setScale(2)
  end, 'only an attached panel')
  title:destroy()
  state.fixture:close()
end)

test('an attached panel stays tangent to a curved, tilted target at its bottom edge', function()
  local curved = require '@lunette-plugins/graphics/curved-surface'
  local state = fixture.boot { width = 0.3, height = 0.2 }
  local target: any = {
    dead = false,
    pose = lovr.math.newMat4():translate(0, 1, -1),
    width = 0.4,
    height = 0.3,
    curve = 1,
    curveAxis = math.pi / 4,
  }
  local title =
    state.service:newPanel(state.owner, { name = 'titlebar', presentation = 'attach', target = target, height = 0.04 })
  state.fixture:step()
  local _, height = title:size()
  local surface = curved.surface(target.width, target.height, target.curve, target.curveAxis)
  local inverse = lovr.math.mat4(target.pose):invert()
  local pose = title:pose()
  -- The panel's top edge midpoint lies on the target's bottom edge midpoint, lifted off the surface.
  local u, v, above = curved.toPanel(surface, inverse:mul(pose:mul(0, height / 2, 0)))
  expect.near(u, target.width / 2, 1e-5, 'the top edge is at the bottom edge midpoint')
  expect.near(v, target.height, 1e-5, 'on the target bottom edge')
  expect.near(above, state.service:theme().elevation.contentOffset, 1e-5, 'lifted by the content offset')
  -- The panel faces along the surface normal there, which the surface's own tangents determine.
  local function at(du: number, dv: number): vector
    local px, py, pz =
      lovr.math.mat4(target.pose):mul(curved.frame(surface, target.width / 2 + du, target.height + dv, 0)):getPosition()
    return vector.pack(px, py, pz)
  end
  local step = 1e-4
  local right = at(step, 0) - at(-step, 0)
  local down = at(0, step) - at(0, -step)
  local facing = vector.normalize(vector.cross(down, right))
  local fx, fy, fz = pose:mul(0, 0, 1, 0)
  expect.near(vector.dot(vector.pack(fx, fy, fz), facing), 1, 1e-4, 'the panel faces along the surface normal')
  title:destroy()
  state.fixture:close()
end)

test('a panel with an opening place opens there facing the head, and one without opens straight ahead', function()
  local eyes = vector.create(1, 1.5, 0)
  local head = { position = eyes, forward = vector.create(0, 0, -1) }
  local function opened(opens: any): (vector, vector)
    local record: any = {
      presentation = 'world',
      placeAhead = true,
      visible = true,
      options = { name = 'opening', opens = opens },
      pose = lovr.math.newMat4(),
    }
    presentation.place(record, head, 0, {} :: any, function(): number
      return 1.2
    end)
    return vector.pack(record.pose:getPosition()), vector.create(record.pose:mul(0, 0, 1, 0))
  end
  local at, front = opened { distance = 0.6, drop = 0.7 }
  expect.near(vector.magnitude(at - vector.create(1, 0.8, -0.6)), 0, 1e-5, '0.6 m ahead and 0.7 m below the eyes')
  expect.near(vector.dot(front, vector.normalize(eyes - at)), 1, 1e-5, 'its front points at the head')
  local beside, parallel = opened { distance = 0.6, drop = 0.7, side = 0.3 }
  expect.near(vector.magnitude(beside - at - vector.create(0.3, 0, 0)), 0, 1e-5, 'a side moves it to the right')
  expect.near(vector.dot(parallel, front), 1, 1e-5, 'in the same plane')
  local ahead, level = opened(nil)
  expect.near(ahead.y, 1.45, 1e-5, 'without one, just below eye level')
  expect.near(ahead.z, -1.2, 1e-5, 'at the distance that the host chooses')
  expect.near(level.y, 0, 1e-6, 'and upright')
end)

test('a panel opens before what stands on the line of sight, and never against the face', function()
  local own: any = {}
  local function at(distance: number?, dead: boolean?): any
    return {
      dead = dead == true,
      raycast = function(): (number?, number?, number?)
        return if distance then 0 else nil, 0, distance
      end,
    }
  end
  own.raycast = at(0.7).raycast
  own.dead = false
  local function opening(offered: { any }, distance: number?): number
    return presentation.opening(offered, own, vector.zero, vector.pack(0, 0, -1), distance or 1.2)
  end
  expect.equal(opening { own, at(nil), at(3), at(0.8, true) }, 1.2, 'nothing stands before its place')
  expect.near(opening { at(3), at(1) }, 0.9, 1e-6, 'a window a metre away')
  expect.near(opening { at(0.62) }, 0.6, 1e-6, 'one that leaves little room')
  expect.equal(opening { at(0.3) }, 1.2, 'the menu on a raised wrist does not count')
  expect.near(opening({}, 0.4), 0.4, 1e-6, 'a user can ask for less')
end)

test('a panel opens at a pose or at a place relative to the head, not both', function()
  local provider = made()
  local function make(options: { [string]: any }): () -> ()
    return function()
      options.name = 'opening'
      panels.new(provider, {} :: any, options :: any)
    end
  end
  expect.raises(make { opens = { distance = 0.6, drop = 0.7 }, pose = lovr.math.newMat4() }, 'a pose or relative')
  expect.raises(make { opens = { distance = 0, drop = 0.7 } }, 'opening distance is a positive length')
  expect.raises(make { opens = { distance = 0.6, drop = 0 / 0 } }, 'an opening drop is a finite length')
  expect.raises(make { opens = { distance = 0.6, drop = 0, side = math.huge } }, 'an opening side is a finite length')
end)

return test
