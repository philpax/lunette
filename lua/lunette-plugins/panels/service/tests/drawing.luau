local testing = require '@testing'
local expect = testing.expect
local contract = require '@lunette-contracts/panels'
local drawing = require '../private/draw'

local test = testing.suite()

type Native = testing.Native
type Window = testing.Window
type Context = testing.Context
type Texture = { read name: string, read getDimensions: (() -> (number, number))? }
type Crop = { x: number, y: number, width: number, height: number }
type Child = {
  id: number,
  kind: 'subsurface' | 'popup',
  below: boolean,
  x: number,
  y: number,
  width: number,
  height: number,
  crop: Crop,
  texture: Texture,
  opaque: boolean,
}
type Layer = {
  read setViewport: (Layer, number, number, number, number) -> (),
  read setPosition: () -> (),
  read setOrientation: () -> (),
  read setDimensions: () -> (),
  read setCurve: (Layer, number) -> (),
}
type Drawable = {
  read draw: (Drawable, typeof(testing.native().events.pass)) -> (),
  read claim: { granted: boolean, layer: Layer | false },
}
type Config = testing.ConfiguredInput<typeof(require('../').define)>

local function start(config: Config?): (Native, testing.Session, contract.Service, Context, Window)
  local native = testing.native()
  local session = testing.start {
    'theme',
    { id = 'panels', definition = require('../').definition, config = config },
  }
  local observed = session:observe(contract.capability)
  local window = native.newWindow(1)
  window.getTexture = function(): Texture
    return {
      name = 'desktop pixels',
      getDimensions = function(): (number, number)
        return 2000, 1000
      end,
    }
  end
  return native, session, observed.service, observed.context, window
end

local function grantLayer(panel: Drawable, viewports: { { number } }, curves: { number }?)
  panel.claim.granted = true
  panel.claim.layer = {
    setViewport = function(_: Layer, x: number, y: number, width: number, height: number)
      viewports[#viewports + 1] = { x, y, width, height }
    end,
    setPosition = function() end,
    setOrientation = function() end,
    setDimensions = function() end,
    setCurve = function(_: Layer, curve: number)
      if curves then
        curves[#curves + 1] = curve
      end
    end,
  }
end

local function drawn(native: Native, panel: Drawable): { [string]: number }
  table.clear(native.events.draw)
  panel:draw(native.events.pass)
  local counts: { [string]: number } = {}
  for _, call in native.events.draw do
    counts[call[1]] = (counts[call[1]] or 0) + 1
  end
  return counts
end

test('a window draws in the scene by default, and skips it only while an opted-in layer is granted', function()
  -- A square window draws a plain quad.
  local native, session, panels, owner, window = start { style = { windowRadius = 0 } }
  local plain = panels:fromWindow(owner, window)
  expect.equal(#native.events.claims, 0, 'the default claims no layer')
  expect.equal(drawn(native, plain).plane, 1, 'the content plane')
  session:close()

  native, session, panels, owner, window = start { rendering = 'layer' }
  local layered = panels:fromWindow(owner, window)
  expect.equal(#native.events.claims, 1, 'the opted-in claim')
  grantLayer(layered, {})
  layered:update()
  local granted = drawn(native, layered)
  expect.falsy(granted.plane or granted.draw, 'a granted layer draws no scene content')
  layered.claim.granted = false
  layered:update()
  local refused = drawn(native, layered)
  expect.truthy(refused.plane or refused.draw, 'a refused layer falls back to the scene')
  session:close()
end)

test('content decodes its colour and restores the pass state it inherited', function()
  local native, session, panels, owner, window = start()
  local panel = panels:fromWindow(owner, window)
  local pass, recorder = native.events.pass, native.events.render
  pass:setShader 'caller shader'
  pass:setColor(0.2, 0.4, 0.6, 0.8)
  local caller = recorder:checkpoint()
  table.clear(native.events.draw)
  panel:draw(pass)
  local shader: typeof(testing.native().events.render:newShader('', ''))?
  for _, call in native.events.draw do
    shader = shader or (call[1] == 'draw' or call[1] == 'plane') and call.state.setShader[1]
  end
  expect.truthy(shader and shader.fragment:find('gammaToLinear', 1, true), 'encoded pixels are decoded')
  recorder:assertRestored(caller)
  session:close()
end)

test('chrome draws a ring and title in theme colours when a panel or the configuration asks', function()
  local native, session, panels, owner, window = start()
  expect.equal(drawn(native, panels:fromWindow(owner, window, { height = 1 })).text, nil, 'no chrome by default')
  local theme = session:observe(require('@lunette-contracts/theme').capability)
  theme.service:setMode 'light'
  local ink = theme.service:current().colors.ink
  local framed = panels:fromWindow(owner, native.newWindow(2), { height = 1, chrome = true })
  drawn(native, framed)
  local title: typeof(testing.native().events.draw[1])?
  for _, call in native.events.draw do
    title = if call[1] == 'text' then call else title
  end
  expect.equal(title.state.setColor[1], ink[1], "the title takes the live theme's ink")
  session:close()

  native, session, panels, owner, window = start { chrome = true }
  expect.equal(panels:fromWindow(owner, window, { height = 1 }).chrome, true, 'the configured default')
  expect.equal(panels:fromWindow(owner, native.newWindow(2), { chrome = false }).chrome, false, "a panel's own option")
  session:close()
end)

test('a cropped window samples only its crop in the scene', function()
  local native, session, panels, owner, window = start { style = { windowRadius = 0 } }
  local panel = panels:fromWindow(owner, window)
  local made = native.events.render.meshAcquisitions
  expect.equal(drawn(native, panel).plane, 1, 'an uncropped window draws a plain quad')

  window.sourceCrop = { 0.25, 0.5, 0.5, 0.25 }
  local counts = drawn(native, panel)
  expect.equal(counts.draw, 1, 'a cropped window draws a mesh')
  local vertices = made[#made].vertices
  local corners = { { 0.25, 0.5 }, { 0.75, 0.5 }, { 0.25, 0.75 }, { 0.75, 0.75 } }
  for corner, index in { 1, 3, 2, 4 } do
    expect.equal(vertices[index][7], corners[corner][1], 'u of corner ' .. corner)
    expect.equal(vertices[index][8], corners[corner][2], 'v of corner ' .. corner)
  end

  drawn(native, panel)
  expect.equal(#made, 1, 'an unchanged crop keeps its mesh')
  window.sourceCrop = { 0, 0, 0.5, 1 }
  drawn(native, panel)
  expect.equal(#made, 2, 'a changed crop replaces the mesh')
  session:close()
end)

test('a layer is claimed at the texture size and shows only the crop', function()
  local native, session, panels, owner, window = start { rendering = 'layer' }
  window.width, window.height = 1000, 500
  local panel = panels:fromWindow(owner, window)
  local claim = native.events.claims[1]
  expect.equal(claim.width, 2000, 'the claim holds the whole texture across')
  expect.equal(claim.height, 1000, 'the claim holds the whole texture down')

  local viewports: { { number } } = {}
  grantLayer(panel, viewports)
  panel:update()
  expect.equal(table.concat(viewports[1], ' '), '0 0 2000 1000', 'an uncropped window shows the whole texture')

  window.sourceCrop = { 0.25, 0.5, 0.5, 0.25 }
  panel:update()
  expect.equal(table.concat(viewports[2], ' '), '500 500 1000 250', 'a cropped window shows its crop')
  panel:update()
  expect.equal(#viewports, 2, 'an unchanged crop sets no viewport again')
  session:close()
end)

local FULL = { x = 0, y = 0, width = 1, height = 1 }

local function video(): Child
  return {
    id = 21,
    kind = 'subsurface',
    below = true,
    x = 0,
    y = 0,
    width = 500,
    height = 250,
    crop = FULL,
    texture = { name = 'video' },
    opaque = true,
  }
end

local function menu(): Child
  return {
    id = 20,
    kind = 'popup',
    below = false,
    x = 100,
    y = 100,
    width = 200,
    height = 100,
    crop = FULL,
    texture = { name = 'menu' },
    opaque = false,
  }
end

-- The texture each content draw samples, in drawing order, with the depth it is drawn at.
local function sampled(native: Native, panel: Drawable): ({ string }, { number })
  table.clear(native.events.draw)
  panel:draw(native.events.pass)
  local names: { string } = {}
  local depths: { number } = {}
  for _, call in native.events.draw do
    if call[1] == 'draw' or call[1] == 'plane' then
      local material = call.state.setMaterial and call.state.setMaterial[1]
      if material then
        names[#names + 1] = material.name
        local pose = lovr.math.mat4(call.transform):mul(if call[1] == 'plane' then call[2] else call[3])
        -- A child's mesh carries its distance from the window.
        local vertices = if call[1] == 'draw' then call[2].vertices else nil
        local _, _, z = pose:mul(0, 0, if vertices then vertices[1][3] else 0, 1)
        depths[#depths + 1] = z
      end
    end
  end
  return names, depths
end

test('a window draws the children below it first and the children above it last, each with its texture', function()
  local native, session, panels, owner, window = start()
  local panel = panels:fromWindow(owner, window, { pose = lovr.math.newMat4():translate(0, 1, -2) })
  window.children = { video(), menu() }

  local names, depths = sampled(native, panel)
  expect.equal(table.concat(names, ', '), 'video, desktop pixels, menu', 'the drawing order')
  expect.truthy(depths[1] < depths[2], 'the child below sits behind the window')
  expect.truthy(depths[3] > depths[2], 'the child above sits in front of the window')
  session:close()
end)

test("a child's mesh is kept while it is unchanged, and released once the child goes", function()
  local native, session, panels, owner, window = start()
  local panel = panels:fromWindow(owner, window)
  local made = native.events.render.meshAcquisitions
  window.children = { menu() }
  sampled(native, panel)
  local first = #made
  sampled(native, panel)
  expect.equal(#made, first, 'an unchanged child keeps its mesh')

  local moved = menu()
  moved.x = 300
  window.children = { moved }
  sampled(native, panel)
  expect.equal(#made, first + 1, 'a moved child gets a new mesh')
  expect.truthy(made[first].released, 'and its old mesh is released')

  window.children = {}
  local names = sampled(native, panel)
  expect.equal(table.concat(names, ', '), 'desktop pixels', 'only the window is drawn')
  expect.truthy(made[#made].released, 'the gone child releases its mesh')

  window.children = { menu() }
  sampled(native, panel)
  session:close()
end)

test('a layer-rendered window with children gives up its layer while they show', function()
  local native, session, panels, owner, window = start { rendering = 'layer' }
  local panel = panels:fromWindow(owner, window)
  expect.equal(#native.events.claims, 1, 'the claim')
  grantLayer(panel, {})
  panel:update()
  expect.falsy(drawn(native, panel).plane, 'the granted layer draws the window')

  window.children = { menu() }
  panel:update()
  expect.truthy(native.events.claims[1].dead, 'the claim is released, so the layer cannot cover the menu')
  local names = sampled(native, panel)
  expect.equal(table.concat(names, ', '), 'desktop pixels, menu', 'the scene draws the window and its menu')
  panel:update()
  expect.equal(#native.events.claims, 1, 'no claim is made while the menu shows')

  window.children = {}
  panel:update()
  expect.equal(#native.events.claims, 2, 'the window claims a layer again once the menu goes')
  session:close()
end)

-- UVs for top-left, top-right, bottom-left, and bottom-right of each `wl_output.transform`.
local TRANSFORMS = {
  { 'normal', { { 0, 0 }, { 1, 0 }, { 0, 1 }, { 1, 1 } } },
  { 'rot90', { { 0, 1 }, { 0, 0 }, { 1, 1 }, { 1, 0 } } },
  { 'rot180', { { 1, 1 }, { 0, 1 }, { 1, 0 }, { 0, 0 } } },
  { 'rot270', { { 1, 0 }, { 1, 1 }, { 0, 0 }, { 0, 1 } } },
  { 'flipped', { { 1, 0 }, { 0, 0 }, { 1, 1 }, { 0, 1 } } },
  { 'flipped90', { { 0, 0 }, { 0, 1 }, { 1, 0 }, { 1, 1 } } },
  { 'flipped180', { { 0, 1 }, { 1, 1 }, { 0, 0 }, { 1, 0 } } },
  { 'flipped270', { { 1, 1 }, { 1, 0 }, { 0, 1 }, { 0, 0 } } },
}

test('a capture draws the UVs of its transform, and a changed transform replaces the mesh', function()
  local function shader(): Shader
    return lovr.graphics.newShader('unlit', 'unlit')
  end
  local style = { windowRadius = 0, monitorRadius = 0 }
  local native = testing.native()
  local made = native.events.render.meshAcquisitions
  local monitor = native.newMonitor 'display'
  monitor.getTexture = function(): Texture
    return { name = 'captured pixels' }
  end
  local target = {
    kind = 'monitor',
    source = monitor,
    pose = lovr.math.newMat4(),
    width = 2,
    height = 1,
    curve = 0.4,
    curveAxis = 0,
  }
  for _, case in TRANSFORMS do
    monitor.frameTransform = case[1]
    drawing.content(target, native.events.pass, style, shader)
    local vertices = made[#made].vertices
    for corner, expected in case[2] do
      local found = false
      for _, vertex in vertices do
        found = found or (vertex[7] == expected[1] and vertex[8] == expected[2])
      end
      expect.truthy(found, case[1] .. `: the UVs of corner {corner}`)
    end
  end
  expect.equal(#made, #TRANSFORMS, 'each transform made its own mesh')
  expect.truthy(made[1].released, 'a replaced mesh is released')
end)

test('a curved window keeps its composition layer only where the headset supports cylinder layers', function()
  local native = testing.native()
  native.events.layerCurve = false
  local session = testing.start {
    'theme',
    { id = 'panels', definition = require('../').definition, config = { rendering = 'layer' } },
  }
  local observed = session:observe(contract.capability)
  local window = native.newWindow(5)
  window.getTexture = function(): Texture
    return {
      name = 'curved pixels',
      getDimensions = function(): (number, number)
        return 2000, 1000
      end,
    }
  end
  local panel = observed.service:fromWindow(observed.context, window, { height = 1, curve = 0.5 })
  expect.equal(#native.events.claims, 0, 'a curved window claims no layer without the feature')
  expect.falsy(panel.claim, 'the curved window falls back to the scene')
  native.events.layerCurve = true
  observed.service:update()
  expect.equal(#native.events.claims, 1, 'the layer returns once the feature appears')
  expect.truthy(panel.claim, 'the curved window holds the layer')
  native.events.layerCurve = false
  observed.service:update()
  expect.falsy(panel.claim, 'losing the feature releases the layer again')
  session:close()
end)

test('an unchanged panel keeps its meshes, and a new axis bends the content, outline, and child meshes', function()
  local native, session, panels, owner, window = start { style = { windowRadius = 0.1 } }
  local panel = panels:fromWindow(owner, window, { height = 1, chrome = true, curve = 0.5 })
  local made = native.events.render.meshAcquisitions
  -- The vertices of the meshes the panel still holds, one entry per mesh.
  local function held(): { string }
    local shapes: { string } = {}
    for _, mesh in made do
      if not mesh.released then
        local numbers: { string } = {}
        for _, vertex in mesh.vertices do
          for _, value in vertex do
            numbers[#numbers + 1] = string.format('%.6f', value)
          end
        end
        shapes[#shapes + 1] = table.concat(numbers, ',')
      end
    end
    return shapes
  end
  window.children = { menu() }
  drawn(native, panel)
  local first = held()
  local acquired = #made
  expect.truthy(#first > 1, 'the content and its decorations are drawn as meshes')
  drawn(native, panel)
  expect.equal(#made, acquired, 'an unchanged panel acquires no new meshes')
  expect.equal(table.concat(held(), '|'), table.concat(first, '|'), 'and draws the same vertices')
  panel:setCurve(0.5, math.pi / 4, true)
  drawn(native, panel)
  local tilted = held()
  expect.equal(#tilted, #first, 'the tilted panel holds the same meshes')
  for index, shape in tilted do
    expect.truthy(shape ~= first[index], `mesh {index} bends over the new axis`)
  end
  session:close()
end)

test('a tilted or signed window draws in the scene and releases its layer', function()
  local native, session, panels, owner, window = start { rendering = 'layer' }
  local panel = panels:fromWindow(owner, window, { height = 1 })
  expect.equal(#native.events.claims, 1, 'the flat window claims')
  expect.truthy(panel:setCurve(0.5, math.pi / 4, true), 'the tilted curve applies')
  panels:update()
  expect.truthy(native.events.claims[1].dead, 'the tilted window releases its claim')
  expect.falsy(panel.claim, 'the tilted window holds no layer')
  local tilted = drawn(native, panel)
  expect.truthy(tilted.plane or tilted.draw, 'the scene draws the tilted content')
  expect.truthy(panel:setCurve(-0.5, 0, true), 'the signed curve applies')
  panels:update()
  expect.falsy(panel.claim, 'the signed window holds no layer')
  local signed = drawn(native, panel)
  expect.truthy(signed.plane or signed.draw, 'the scene draws the signed content')
  session:close()
end)

test('an untilted positive window keeps its layer', function()
  local native, session, panels, owner, window = start { rendering = 'layer' }
  local panel = panels:fromWindow(owner, window, { height = 1, curve = 0.5 })
  panels:update()
  expect.equal(#native.events.claims, 1, 'the curved window claims')
  expect.truthy(panel.claim, 'the untilted curve holds the layer')
  grantLayer(panel, {})
  panels:update()
  expect.equal(drawn(native, panel).plane, nil, 'the granted layer draws no scene content')
  session:close()
end)

test('a window that a scale bends anew keeps its layer', function()
  local native, session, panels, owner, window = start { rendering = 'layer' }
  local panel = panels:fromWindow(owner, window, { width = 1, curve = 0.5 })
  panels:update()
  local claim = panel.claim
  local curves: { number } = {}
  grantLayer(panel, {}, curves)
  panels:update()
  for _, width in { 1.25, 2 } do
    panel:setSize(width)
    panel:setCurve(0.5 / width)
    expect.equal(panel.claim, claim, 'the claim holds through the change')
    panels:update()
    expect.near(curves[#curves], 0.5 / width, 1e-12, 'and the layer takes the new curve')
  end
  expect.equal(#native.events.claims, 1, 'so no other layer is claimed')
  session:close()
end)

test('a flat window keeps and drives its layer whatever its axis', function()
  local native, session, panels, owner, window = start { rendering = 'layer' }
  local panel = panels:fromWindow(owner, window, { height = 1, curveAxis = math.pi / 4 })
  expect.equal(#native.events.claims, 1, 'the flat window claims')
  local curves: { number } = {}
  grantLayer(panel, {}, curves)
  panels:update()
  expect.truthy(panel.claim, 'the flat window keeps its layer')
  expect.equal(curves[#curves], 0, 'the layer is driven flat')
  expect.equal(drawn(native, panel).plane, nil, 'the granted layer draws no scene content')
  session:close()
end)

test('a window returns to the layer when its axis returns to zero', function()
  local native, session, panels, owner, window = start { rendering = 'layer' }
  local panel = panels:fromWindow(owner, window, { height = 1, curve = 0.5 })
  panel:setCurve(0.5, math.pi / 2, true)
  panels:update()
  expect.falsy(panel.claim, 'the tilted window draws in the scene')
  panel:setCurve(0.5, 0, true)
  panels:update()
  expect.equal(#native.events.claims, 2, 'the window claims again at axis zero')
  expect.truthy(panel.claim, 'the untilted window holds the layer')
  session:close()
end)

test('a window widened past the curve limit keeps its layer and hit test on one clamped curve', function()
  local native, session, panels, owner, window = start { rendering = 'layer' }
  local panel = panels:fromWindow(owner, window, { height = 1 })
  panel:setSize(4.1, nil)
  expect.truthy(panel:setCurve(4, nil, true), 'the tight curve applies')
  panels:update()
  expect.truthy(panel.claim, 'the widened window claims a layer')
  local curves: { number } = {}
  panel.claim.granted = true
  panel.claim.layer = {
    setViewport = function() end,
    setPosition = function() end,
    setOrientation = function() end,
    setDimensions = function() end,
    setCurve = function(_: Layer, curve: number)
      curves[#curves + 1] = curve
    end,
  }
  panels:update()
  local expected = 2 * math.pi / 4.1
  expect.near(curves[#curves], expected, 1e-6, 'the layer takes the shared clamp')
  expect.near(panel.curve, 4, 1e-9, 'the panel keeps the asked-for curve')
  session:close()
end)

return test
