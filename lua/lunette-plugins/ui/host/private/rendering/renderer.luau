-- Draws packed panels: one instanced draw per batch of boxes through the toolkit shader, then one draw per image, then
-- one instanced draw for the glyphs on each page of the native glyph atlas. Every panel is recorded again in every frame,
-- and each call into the pass costs about as much as any other, so what a panel sends stays in buffers that it keeps
-- until its content or its settings change.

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
  imageData: upload.Layout,
  images: images.Cache,
  atlas: lunette.GlyphAtlas,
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
    local resources: Resources
    resources = {
      mesh = mesh,
      columns = gridMesh(GRID_DIVISIONS, 1),
      rows = gridMesh(1, GRID_DIVISIONS),
      cells = gridMesh(CELL_DIVISIONS, CELL_DIVISIONS),
      boxShader = keep(lovr.graphics.newShader(shader.boxVertex, shader.boxFragment, { label = 'ui/boxes' })),
      glyphShader = keep(
        lovr.graphics.newShader(
          shader.glyphVertex,
          shader.glyphFragment(atlas.range / atlas.pageSize),
          { label = 'ui/glyphs' }
        )
      ),
      imageShader = keep(lovr.graphics.newShader(shader.imageVertex, shader.imageFragment, { label = 'ui/images' })),
      quad = quad(keep),
      images = cache,
      boxes = upload.layout('Boxes', shader.SLOTS, shader.BATCH),
      imageData = upload.layout('Image', shader.IMAGE_SLOTS, 1),
      atlas = atlas,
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

-- How far a panel that a dialog blocks moves towards black, so it is plain that it takes no presses.
local BLOCKED_SCRIM = 0.45

-- The steps that the opacity of a whole panel takes, so that a slow fade does not make a settings block for each frame.
local OPACITY_STEPS = 64

-- The panel's settings block, made again when the panel's size, its bend, the theme, its opacity, or whether a dialog
-- blocks the panel changes. A buffer that a draw used is never written again, so a change makes a new one.
local function settings(
  packed: pack.Packed,
  panel: records.Panel,
  curve: number,
  colors: uiHost.Colors,
  blocked: boolean,
  opacity: number
): Buffer
  local held = if opacity < 1 then packed.faded else packed.settings
  if
    held
    and held.width == panel.width
    and held.height == panel.height
    and held.curve == curve
    and held.axis == panel.curveAxis
    and held.blocked == blocked
    and held.opacity == opacity
    and held.colors == colors
  then
    return held.buffer
  end
  local light, dark = colors.edgeLight, colors.edgeDark
  local buffer = upload.whole({
    panel.width,
    panel.height,
    1 - opacity,
    0,
    curve,
    if curve ~= 0 then 1 else 0,
    math.cos(panel.curveAxis),
    math.sin(panel.curveAxis),
    0,
    0,
    0,
    if blocked then BLOCKED_SCRIM else 0,
    light[1],
    light[2],
    light[3],
    light[4] or 1,
    dark[1],
    dark[2],
    dark[3],
    dark[4] or 1,
  }, shader.PANEL_SLOTS)
  local made: pack.Settings = {
    buffer = buffer,
    width = panel.width,
    height = panel.height,
    curve = curve,
    axis = panel.curveAxis,
    blocked = blocked,
    opacity = opacity,
    colors = colors,
  }
  if opacity < 1 then
    packed.faded = made
  else
    packed.settings = made
  end
  if held then
    held.buffer:release()
  end
  return buffer
end

-- Starts a layer of a panel. Only its first layer sends the settings: a pass keeps a block that the next shader declares
-- alike, and the state that surrounds a volume's draw restores it.
local function layer(pass: Pass, using: Shader, panelSettings: Buffer, first: boolean): ()
  pass:setShader(using)
  if first then
    pass:send('Panel', panelSettings)
  end
end

local function drawBoxes(
  resources: Resources,
  pass: Pass,
  packed: pack.Packed,
  panelSettings: Buffer,
  centre: Mat4,
  curve: number,
  axis: number
): ()
  if packed.count == 0 then
    return
  end
  layer(pass, resources.boxShader, panelSettings, true)
  local mesh = if curve ~= 0 then gridFor(resources, axis) else resources.mesh
  if packed.count > packed.own then
    -- The markers are this frame's, so the data with them is too.
    upload.once(resources.boxes, pass, mesh, centre, packed.boxes, packed.count)
    return
  end
  local uploaded = packed.uploaded
  local buffer = uploaded.boxes or upload.buffer(resources.boxes, packed.boxes, packed.count)
  uploaded.boxes = buffer
  upload.draw(resources.boxes, pass, mesh, centre, buffer, packed.count)
end

-- The instance data of the images, each with its texture's size class.
local function imageBuffer(resources: Resources, runs: { pack.ImageRun }): Buffer
  local data: { number } = {}
  for _, run in runs do
    run.class = images.class(run.width, run.height)
    local tint, clip = run.tint, run.clip
    local red, green, blue = lovr.math.gammaToLinear(tint[1], tint[2], tint[3])
    for _, value in
      {
        run.x,
        run.y,
        run.width,
        run.height,
        clip[1],
        clip[2],
        clip[3],
        clip[4],
        red,
        green,
        blue,
        tint[4] or 1,
        run.z,
        0,
        0,
        0,
      }
    do
      data[#data + 1] = value
    end
  end
  return upload.buffer(resources.imageData, data, #runs)
end

local function drawImages(
  resources: Resources,
  pass: Pass,
  packed: pack.Packed,
  panelSettings: Buffer,
  centre: Mat4,
  curve: number
): ()
  local runs = packed.images
  if #runs == 0 then
    return
  end
  local uploaded, layout = packed.uploaded, resources.imageData
  local buffer = uploaded.images or imageBuffer(resources, runs)
  uploaded.images = buffer
  -- An image on a curved panel is divided, so that the vertex stage bends it with the surface beneath; a single quad
  -- would cut a chord through the curve and sink into the face it sits on.
  local mesh = if curve ~= 0 then resources.cells else resources.quad
  layer(pass, resources.imageShader, panelSettings, packed.count == 0)
  pass:setDepthWrite(false)
  for index, run in runs do
    pass:setMaterial(images.texture(resources.images, run.source, run.class :: number))
    pass:send(layout.name, buffer, (index - 1) * layout.stride, layout.bytes)
    pass:draw(mesh, centre)
  end
end

-- Calls each volume's draw with the pass at the centre of its base. A curved panel's base sits on the cylinder at
-- the volume's centre, turned to the tangent there, as `bend` in the shaders places a point.
local function drawVolumes(
  pass: Pass,
  panel: records.Panel,
  packed: pack.Packed,
  scrim: number,
  opacity: number,
  protect: (string, () -> ()) -> boolean
): ()
  for _, run in packed.volumes do
    local primitive = run.primitive
    if primitive.kind == 'volume' then
      local transform = shape.frame(panel, run.x + run.width / 2, run.y + run.height / 2, run.z)
      local volume: uiHost.Volume = table.freeze {
        width = run.width,
        height = run.height,
        depth = primitive.depth,
        opacity = run.opacity * opacity,
        scrim = scrim,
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

local function drawGlyphs(
  resources: Resources,
  pass: Pass,
  packed: pack.Packed,
  panelSettings: Buffer,
  centre: Mat4
): ()
  if next(packed.glyphCounts) == nil then
    return
  end
  layer(pass, resources.glyphShader, panelSettings, packed.count == 0 and #packed.images == 0)
  pass:setDepthWrite(false)
  local atlas = resources.atlas
  for index, total in packed.glyphCounts do
    atlas:touch(index)
    local texture = page(resources, index)
    local data = packed.glyphs[index]
    if texture and data and total > 0 then
      local uploaded = packed.uploaded.glyphs
      local buffer = uploaded[index] or upload.whole(data, total * shader.GLYPH_SLOTS)
      uploaded[index] = buffer
      pass:setMaterial(texture)
      pass:send('Glyphs', buffer)
      pass:draw(resources.quad, centre, total)
    end
  end
end

-- Ends a frame's drawing, releasing image textures that have gone unused.
function renderer.endFrame(resources: Resources): ()
  images.collect(resources.images)
end

-- Releases the instance data that a packed drawing uploaded, before the panel is packed again.
function renderer.forget(packed: pack.Packed): ()
  local uploaded = packed.uploaded
  if uploaded.boxes then
    uploaded.boxes:release()
    uploaded.boxes = nil
  end
  if uploaded.images then
    uploaded.images:release()
    uploaded.images = nil
  end
  for index, buffer in uploaded.glyphs do
    buffer:release()
    uploaded.glyphs[index] = nil
  end
end

-- Releases everything that a packed drawing uploaded, once the panel is gone.
function renderer.release(packed: pack.Packed): ()
  renderer.forget(packed)
  for _, held in { packed.settings, packed.faded } do
    held.buffer:release()
  end
  packed.settings, packed.faded = nil, nil
end

local function drawPacked(
  resources: Resources,
  pass: Pass,
  panel: records.Panel,
  packed: pack.Packed,
  theme: uiHost.Theme,
  blocked: boolean,
  opacity: number,
  protect: (string, () -> ()) -> boolean
): ()
  local curve, centre = shape.curvature(panel), shape.basis(panel, packed.centre)
  local panelSettings = settings(packed, panel, curve, theme.colors, blocked, opacity)
  pass:setCullMode 'none'
  pass:setBlendMode('alpha', 'alphamultiply')
  drawBoxes(resources, pass, packed, panelSettings, centre, curve, panel.curveAxis)
  drawVolumes(pass, panel, packed, if blocked then BLOCKED_SCRIM else 0, opacity, protect)
  drawImages(resources, pass, packed, panelSettings, centre, curve)
  drawGlyphs(resources, pass, packed, panelSettings, centre)
end

-- Draws a packed panel. A blocked panel is drawn under a scrim. The opacity fades the whole drawing, and is one unless
-- given.
function renderer.draw(
  resources: Resources,
  pass: Pass,
  panel: records.Panel,
  packed: pack.Packed,
  theme: uiHost.Theme,
  blocked: boolean?,
  protect: (string, () -> ()) -> boolean,
  opacity: number?
): ()
  local shown = math.ceil((opacity or 1) * OPACITY_STEPS) / OPACITY_STEPS
  pass:push 'state'
  local ok, failure = (pcall :: any)(drawPacked, resources, pass, panel, packed, theme, blocked == true, shown, protect)
  pass:pop 'state'
  if not ok then
    error(failure, 0)
  end
end

return renderer
