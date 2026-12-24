-- Draws packed panels: one instanced draw per batch of boxes through the toolkit shader, then images, then one
-- instanced draw per batch of glyphs on each page of the native glyph atlas.

local lunette = require '@lunette'
local uiHost = require '@lunette-contracts/ui-host'
local records = require '../records'
local shape = require '../shape'
local stale = require '../stale'
local shader = require './shader'
local pack = require './pack'
local images = require './images'
local upload = require './upload'

local renderer = {}

-- Segments per rounded corner of the template prism.
local CORNER_SEGMENTS = 6

export type Resources = {
  mesh: Mesh,
  -- Flat grids across the box, which the vertex stage can bend; boxes on curved panels use the one subdivided along
  -- the direction the panel bends: columns about a vertical axis, rows about a horizontal one, and both otherwise.
  columns: Mesh,
  rows: Mesh,
  cells: Mesh,
  boxShader: Shader,
  glyphShader: Shader,
  imageShader: Shader,
  -- A unit quad from 0 to 1, y down, that each glyph instance scales.
  quad: Mesh,
  boxes: upload.Layout,
  glyphData: upload.Layout,
  images: images.Cache,
  atlas: lunette.GlyphAtlas,
  -- The distance that a glyph's field covers, across and down an atlas page.
  glyphRange: { number },
  -- A texture per atlas page and the page revision it holds.
  pages: { [number]: { texture: Texture, revision: number } },
  -- Placements by face and glyph id; false marks a glyph that draws nothing.
  placements: { [number]: { [number]: pack.Glyph | false } },
  -- Reports a glyph that could not be generated, once per glyph.
  report: (string) -> (),
  -- The atlas epoch the placements were answered in.
  epoch: number,
  -- `renderer.glyph` with these resources, made once for every pack.
  glyphs: pack.Glyphs,
}

export type Template = { vertices: { { number } }, indices: { number } }

-- A rounded prism of unit parameters: the vertex shader scales the corners by the box's size and radius. Corners
-- run clockwise in panel coordinates, where y grows downward.
function renderer.template(segments: number): Template
  local corners = { { 1, -1, -90 }, { 1, 1, 0 }, { -1, 1, 90 }, { -1, -1, 180 } }
  local ring: { { number } } = {}
  for _, corner in corners do
    for step = 0, segments do
      local angle = math.rad(corner[3] + 90 * step / segments)
      ring[#ring + 1] = { corner[1], corner[2], math.cos(angle), math.sin(angle) }
    end
  end
  local vertices: { { number } } = {}
  local indices: { number } = {}
  -- The top face is a fan around the centre.
  vertices[1] = { 0, 0, 1, 0, 0, 1, 0, 0 }
  for _, point in ring do
    vertices[#vertices + 1] = { point[1], point[2], 1, 0, 0, 1, point[3], point[4] }
  end
  local count = #ring
  for index = 1, count do
    local following = index % count + 1
    table.insert(indices, 1)
    table.insert(indices, 1 + index)
    table.insert(indices, 1 + following)
  end
  -- Each side quad joins a top and a bottom vertex at two ring positions; side normals have no z.
  local sides = #vertices
  for _, point in ring do
    vertices[#vertices + 1] = { point[1], point[2], 1, point[3], point[4], 0, point[3], point[4] }
    vertices[#vertices + 1] = { point[1], point[2], 0, point[3], point[4], 0, point[3], point[4] }
  end
  for index = 1, count do
    local following = index % count + 1
    local top, bottom = sides + (index - 1) * 2 + 1, sides + (index - 1) * 2 + 2
    local nextTop, nextBottom = sides + (following - 1) * 2 + 1, sides + (following - 1) * 2 + 2
    table.insert(indices, top)
    table.insert(indices, bottom)
    table.insert(indices, nextTop)
    table.insert(indices, nextTop)
    table.insert(indices, bottom)
    table.insert(indices, nextBottom)
  end
  return { vertices = vertices, indices = indices }
end

-- Divisions of a grid template along the bend. Thirty-two keeps the chord error under a millimetre across a
-- metre-wide box on a cylinder of one metre radius. A grid divided both ways, for a tilted axis, uses sixteen each
-- way so that each box stays a few hundred vertices.
local GRID_DIVISIONS = 32
local CELL_DIVISIONS = 16

-- A grid of the top face only, with UV running from -1 to 1 across the box.
function renderer.grid(columns: number, rows: number): Template
  local vertices: { { number } } = {}
  local indices: { number } = {}
  for column = 0, columns do
    local u = column / columns * 2 - 1
    for row = 0, rows do
      vertices[#vertices + 1] = { 0, 0, 1, 0, 0, 1, u, row / rows * 2 - 1 }
    end
  end
  for column = 0, columns - 1 do
    for row = 0, rows - 1 do
      local corner = column * (rows + 1) + row + 1
      local right = corner + rows + 1
      table.insert(indices, corner)
      table.insert(indices, corner + 1)
      table.insert(indices, right)
      table.insert(indices, right)
      table.insert(indices, corner + 1)
      table.insert(indices, right + 1)
    end
  end
  return { vertices = vertices, indices = indices }
end

-- The grid template for boxes on a panel bent about this axis.
local function gridFor(resources: Resources, axis: number): Mesh
  local across, along = math.abs(math.sin(axis)), math.abs(math.cos(axis))
  if across < 1e-6 then
    return resources.columns
  elseif along < 1e-6 then
    return resources.rows
  end
  return resources.cells
end

local function quad(keep: <T>(T) -> T): Mesh
  local mesh = keep(lovr.graphics.newMesh({
    { 0, 0, 0, 0, 0, 1, 0, 0 },
    { 1, 0, 0, 0, 0, 1, 1, 0 },
    { 1, 1, 0, 0, 0, 1, 1, 1 },
    { 0, 1, 0, 0, 0, 1, 0, 1 },
  }, { storage = 'gpu' }))
  mesh:setIndices { 1, 2, 3, 1, 3, 4 }
  return mesh
end

-- Finds a glyph's placement in the atlas, remembering each answer, so a glyph crosses into the native atlas once it is
-- placed. A glyph whose field is still being generated draws nothing and is asked for again on a later frame. A glyph the
-- atlas could not generate is remembered as drawing nothing for as long as the resources live, rather than tried and
-- reported again every frame.
function renderer.glyph(resources: Resources, face: number, id: number): (pack.Glyph?, boolean?)
  local known = resources.placements[face]
  if not known then
    known = {}
    resources.placements[face] = known
  end
  local placement = known[id]
  if placement == nil then
    local found, failure, pending = resources.atlas:glyph(face, id)
    if pending then
      return nil, true
    end
    if failure then
      resources.report(failure)
    end
    local answer: pack.Glyph | false = found or false
    known[id] = answer
    return found, false
  end
  return placement or nil, false
end

-- Creates the GPU resources. The returned function releases them. `report` receives a glyph the atlas could not
-- generate.
function renderer.acquire(report: (string) -> ()): (Resources, () -> ())
  local made: { { release: (any) -> () } } = {}
  local cache = images.new()
  local pages: { [number]: { texture: Texture, revision: number } } = {}
  local function keep<T>(value: T): T
    table.insert(made, value :: any)
    return value
  end
  local function release(): ()
    images.release(cache)
    for _, page in pages do
      page.texture:release()
    end
    table.clear(pages)
    for index = #made, 1, -1 do
      made[index]:release()
    end
  end
  local ok, result = pcall(function(): Resources
    local template = renderer.template(CORNER_SEGMENTS)
    local mesh = keep(lovr.graphics.newMesh(template.vertices, { storage = 'gpu' }))
    mesh:setIndices(template.indices)
    local function gridMesh(columns: number, rows: number): Mesh
      local template = renderer.grid(columns, rows)
      local grid = keep(lovr.graphics.newMesh(template.vertices, { storage = 'gpu' }))
      grid:setIndices(template.indices)
      return grid
    end
    local atlas = lunette.glyphAtlas()
    local range = atlas.range / atlas.pageSize
    local resources: Resources
    resources = {
      mesh = mesh,
      columns = gridMesh(GRID_DIVISIONS, 1),
      rows = gridMesh(1, GRID_DIVISIONS),
      cells = gridMesh(CELL_DIVISIONS, CELL_DIVISIONS),
      boxShader = keep(lovr.graphics.newShader(shader.boxVertex, shader.boxFragment, { label = 'ui/boxes' })),
      glyphShader = keep(lovr.graphics.newShader(shader.glyphVertex, shader.glyphFragment, { label = 'ui/glyphs' })),
      imageShader = keep(lovr.graphics.newShader(shader.imageVertex, shader.imageFragment, { label = 'ui/images' })),
      quad = quad(keep),
      images = cache,
      boxes = upload.layout('Boxes', shader.SLOTS, shader.BATCH),
      glyphData = upload.layout('Glyphs', shader.GLYPH_SLOTS, shader.GLYPH_BATCH),
      atlas = atlas,
      glyphRange = { range, range, 0, 0 },
      pages = pages,
      placements = {},
      report = report,
      epoch = 0,
      glyphs = function(face: number, id: number): (pack.Glyph?, boolean?)
        return renderer.glyph(resources, face, id)
      end,
    }
    return resources
  end)
  if not ok then
    release()
    error(result, 0)
  end
  return result, release
end

-- Starts a frame's drawing, placing the glyphs the atlas's workers have finished since the last frame. A page the
-- atlas cleared leaves the remembered placements stale, so they are asked for again.
function renderer.beginFrame(resources: Resources): ()
  local atlas = resources.atlas
  atlas:update()
  if atlas.epoch ~= resources.epoch then
    resources.epoch = atlas.epoch
    table.clear(resources.placements)
  end
end

-- The texture of an atlas page, uploaded again when the page has gained glyphs.
local function page(resources: Resources, index: number): Texture?
  local atlas = resources.atlas
  local revision = atlas:revision(index)
  if revision == nil then
    return nil
  end
  local held = resources.pages[index]
  if held and held.revision == revision then
    return held.texture
  end
  local pixels = atlas:pixels(index)
  if pixels == nil then
    return nil
  end
  local size = atlas.pageSize
  local image = lovr.data.newImage(size, size, 'rgba8', lovr.data.newBlob(pixels, 'ui glyph atlas'))
  if held then
    held.texture:setPixels(image)
    held.revision = revision
    return held.texture
  end
  -- The distance field is data, not colour, so it is sampled without sRGB conversion.
  local texture = lovr.graphics.newTexture(image, {
    mipmaps = false,
    linear = true,
    usage = { 'sample', 'transfer' },
    label = `ui glyph atlas page {index}`,
  })
  resources.pages[index] = { texture = texture, revision = revision }
  return texture
end

-- What the draws of one panel share: its resources, its place, and the scrim over it.
type Scene = {
  resources: Resources,
  pass: Pass,
  panel: records.Panel,
  packed: pack.Packed,
  theme: uiHost.Theme,
  scrim: { number },
  -- The transform of the panel's centre, from its pose and scale.
  centre: Mat4,
  -- The curve that the panel is drawn with.
  curve: number,
  protect: (string, () -> ()) -> boolean,
}

-- Fills in the panel's size and bend. The shaders read the bend as the drawn curve, whether boxes use the bendable grid,
-- and the axis's cosine and sine.
local function measure(packed: pack.Packed, panel: records.Panel, curve: number): ()
  local size, boxBend, contentBend = packed.size, packed.boxBend, packed.contentBend
  size[1], size[2] = panel.width, panel.height
  local across, along = math.cos(panel.curveAxis), math.sin(panel.curveAxis)
  boxBend[1], boxBend[2], boxBend[3], boxBend[4] = curve, if curve ~= 0 then 1 else 0, across, along
  contentBend[1], contentBend[2], contentBend[3], contentBend[4] = curve, 0, across, along
end

local function drawBoxes(scene: Scene): ()
  local resources, pass, packed = scene.resources, scene.pass, scene.packed
  if packed.count == 0 then
    return
  end
  pass:setShader(resources.boxShader)
  pass:send('panelScrim', scene.scrim)
  pass:send('panelSize', packed.size)
  pass:send('panelCurve', packed.boxBend)
  local mesh = if scene.curve ~= 0 then gridFor(resources, scene.panel.curveAxis) else resources.mesh
  pass:send('edgeLight', scene.theme.colors.edgeLight)
  pass:send('edgeDark', scene.theme.colors.edgeDark)
  if packed.count > packed.own then
    -- The markers are this frame's, so the data with them is too.
    upload.once(resources.boxes, pass, mesh, scene.centre, packed.boxes, packed.count)
    return
  end
  local uploaded = packed.uploaded
  local buffer = uploaded.boxes or upload.buffer(resources.boxes, packed.boxes, packed.count)
  uploaded.boxes = buffer
  upload.draw(resources.boxes, pass, mesh, scene.centre, buffer, packed.count)
end

local function drawImages(scene: Scene): ()
  local resources, pass, packed = scene.resources, scene.pass, scene.packed
  if #packed.images == 0 then
    return
  end
  pass:setShader(resources.imageShader)
  pass:send('panelScrim', scene.scrim)
  pass:setDepthWrite(false)
  pass:send('panelCurve', packed.contentBend)
  pass:send('panelSize', packed.size)
  -- On a curved panel the quad is subdivided so that the vertex stage bends it with the surface beneath; a single
  -- quad would cut a chord through the curve and sink into the face it sits on.
  local segments = if scene.curve ~= 0 then CELL_DIVISIONS else 1
  for _, run in packed.images do
    local sent = run.sent
      or {
        class = images.class(run.width, run.height),
        rect = { run.x, run.y, run.width, run.height },
        elevation = { run.z, 0, 0, 0 },
      }
    run.sent = sent
    local tint = run.tint
    pass:setMaterial(images.texture(resources.images, run.source, sent.class))
    pass:setColor(tint[1], tint[2], tint[3], tint[4] or 1)
    pass:send('imageClip', run.clip)
    pass:send('imageRect', sent.rect)
    pass:send('imageElevation', sent.elevation)
    pass:plane(scene.centre, 'fill', segments, segments)
  end
  pass:setMaterial(nil)
end

-- Calls each volume's draw with the pass at the centre of its base. A curved panel's base sits on the cylinder at
-- the volume's centre, turned to the tangent there, as `bend` in the shaders places a point.
local function drawVolumes(scene: Scene): ()
  local pass, panel, packed, scrim, protect = scene.pass, scene.panel, scene.packed, scene.scrim, scene.protect
  for _, run in packed.volumes do
    local primitive = run.primitive
    if primitive.kind == 'volume' then
      local transform = shape.frame(panel, run.x + run.width / 2, run.y + run.height / 2, run.z)
      local volume: uiHost.Volume = table.freeze {
        width = run.width,
        height = run.height,
        depth = primitive.depth,
        opacity = run.opacity,
        scrim = scrim[4],
        pose = transform,
      }
      pass:push 'state'
      pass:push 'transform'
      local ok = protect(`ui: volume of {run.kind}`, function(): ()
        pass:transform(transform)
        primitive.draw(pass, volume)
      end)
      pass:pop 'transform'
      pass:pop 'state'
      if not ok then
        primitive.failed = true
        stale.packing(panel)
      end
    end
  end
end

local function drawGlyphs(scene: Scene): ()
  local resources, pass, packed = scene.resources, scene.pass, scene.packed
  if next(packed.glyphCounts) == nil then
    return
  end
  pass:setShader(resources.glyphShader)
  pass:send('panelScrim', scene.scrim)
  pass:setDepthWrite(false)
  pass:send('panelPose', scene.centre)
  pass:send('panelCurve', packed.contentBend)
  pass:send('panelSize', packed.size)
  local atlas = resources.atlas
  pass:send('glyphRange', resources.glyphRange)
  for index, total in packed.glyphCounts do
    atlas:touch(index)
    local texture = page(resources, index)
    local data = packed.glyphs[index]
    if texture and data and total > 0 then
      pass:setMaterial(texture)
      local uploaded = packed.uploaded.glyphs
      local buffer = uploaded[index] or upload.buffer(resources.glyphData, data, total)
      uploaded[index] = buffer
      upload.draw(resources.glyphData, pass, resources.quad, lovr.math.mat4(), buffer, total)
    end
  end
  pass:setMaterial(nil)
end

-- Ends a frame's drawing, releasing image textures that have gone unused.
function renderer.endFrame(resources: Resources): ()
  images.collect(resources.images)
end

-- Releases what a packed drawing uploaded, before the panel is packed again or once it is gone.
function renderer.forget(packed: pack.Packed): ()
  local uploaded = packed.uploaded
  if uploaded.boxes then
    uploaded.boxes:release()
    uploaded.boxes = nil
  end
  for index, buffer in uploaded.glyphs do
    buffer:release()
    uploaded.glyphs[index] = nil
  end
end

-- How far a panel that a dialog blocks moves towards black, so it is plain that it takes no presses.
local BLOCKED_SCRIM = 0.45
local CLEAR = table.freeze { 0, 0, 0, 0 }
local BLOCKED = table.freeze { 0, 0, 0, BLOCKED_SCRIM }

local function drawScene(scene: Scene): ()
  local pass = scene.pass
  pass:setCullMode 'none'
  pass:setBlendMode('alpha', 'alphamultiply')
  pass:setColor(1, 1, 1, 1)
  drawBoxes(scene)
  drawVolumes(scene)
  drawImages(scene)
  drawGlyphs(scene)
end

-- Draws a packed panel. A blocked panel is drawn under a scrim.
function renderer.draw(
  resources: Resources,
  pass: Pass,
  panel: records.Panel,
  packed: pack.Packed,
  theme: uiHost.Theme,
  blocked: boolean?,
  protect: (string, () -> ()) -> boolean
): ()
  local curve = shape.curvature(panel)
  measure(packed, panel, curve)
  pass:push 'state'
  local ok, failure = pcall(drawScene, {
    resources = resources,
    pass = pass,
    panel = panel,
    packed = packed,
    theme = theme,
    scrim = if blocked then BLOCKED else CLEAR,
    centre = shape.basis(panel),
    curve = curve,
    protect = protect,
  })
  pass:pop 'state'
  if not ok then
    error(failure, 0)
  end
end

return renderer
