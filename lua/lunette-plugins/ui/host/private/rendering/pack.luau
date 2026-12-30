-- Packs a panel's recorded primitives into box and glyph instance data. Positions come from the layout and animation of
-- the frame that packs it, so a hover lift or a scroll needs no visual to run again. Where each node's data lies is kept,
-- so that a node that alone changed is written again in its place.

local lunette = require '@lunette'
local uiHost = require '@lunette-contracts/ui-host'
local records = require '../records'
local record = require './record'
local shader = require './shader'
local curved = require '@lunette-plugins/graphics/curved-surface'

local pack = {}

-- Successive primitives of one node step towards the viewer, so coplanar fills and borders do not depth-fight.
local PRIMITIVE_STEP = 0.00001
local UNCLIPPED = table.freeze { -1e6, -1e6, 1e6, 1e6 }
local TRANSPARENT = table.freeze { 0, 0, 0, 0 }

-- A glyph's place in the atlas, as `GlyphAtlas:glyph` answers it, or nil for a glyph that draws nothing.
export type Glyph = lunette.GlyphPlacement
-- The second answer says that the glyph is still being generated, so it can draw on a later frame.
export type Glyphs = (face: number, id: number) -> (Glyph?, boolean?)

export type ImageRun = {
  source: uiHost.ImageSource,
  x: number,
  y: number,
  width: number,
  height: number,
  z: number,
  tint: uiHost.Color,
  clip: { number },
  -- The size class of the texture, once the renderer has drawn the image.
  class: number?,
}

-- A volume to call this frame, placed in panel coordinates with its base at z.
export type VolumeRun = {
  primitive: records.Primitive,
  x: number,
  y: number,
  width: number,
  height: number,
  z: number,
  opacity: number,
  -- The node's kind, for reporting a callback that raises.
  kind: string,
}

-- Where the drawing of a node and of what is in it lies in the packed lists, and what it inherits.
type Span = {
  clip: { number },
  opacity: number,
  boxes: number,
  glyphs: number,
  images: number,
  volumes: number,
  boxesEnd: number,
  glyphsEnd: number,
  imagesEnd: number,
  volumesEnd: number,
}

export type Packed = {
  boxes: { number },
  count: number,
  -- Glyph instance data per atlas page, and the number of glyphs on each.
  glyphs: { [number]: { number } },
  glyphCounts: { [number]: number },
  -- The page of each glyph in drawing order, and its place on the page.
  glyphPages: { number },
  glyphSlots: { number },
  images: { ImageRun },
  volumes: { VolumeRun },
  -- The boxes of the panel itself, which `count` exceeds by the markers added for one frame.
  own: number,
  -- What the panel was packed from, beside its nodes. While all of it stays the same, so does the packed drawing.
  basis: Basis?,
  -- The span of each node that draws, and the tables that the spans reuse.
  spans: { [records.Node]: Span },
  pool: { Span },
  -- The transform of the panel's centre, which every draw writes again.
  centre: Mat4,
  -- The panel's settings as uploaded, and what they were made from.
  settings: Settings?,
  -- The settings of the panel as it is drawn faded at another pose, which leave those of its own drawing in place.
  faded: Settings?,
  -- The instance data as uploaded, kept while the packed drawing lasts.
  uploaded: { boxes: Buffer?, images: Buffer?, glyphs: { [number]: Buffer } },
}

export type Settings = {
  read buffer: Buffer,
  read width: number,
  read height: number,
  read curve: number,
  read axis: number,
  read blocked: boolean,
  read opacity: number,
  read colors: uiHost.Colors,
}

-- `epoch` is the glyph atlas's, whose advance moves glyphs. `passing` says that the drawing holds only for this frame,
-- because a glyph was still being generated or an exiting node was fading.
export type Basis = {
  read epoch: number,
  read opacity: number,
  read lift: number,
  read passing: boolean,
}

-- The grid chords of a curved box rise above the ideal cylinder between samples. Lift text and images by the
-- greatest rise over a panel-sized box, so they do not sink into the box beneath them once the curve is strong or
-- the axis is tilted; the fixed elevation offset alone does not cover it.
function pack.contentLift(panel: records.Panel, theme: uiHost.Theme): number
  local offset = theme.elevation.contentOffset
  local width, height = panel.width or 0, panel.height or 0
  local curve, axis = panel.curve or 0, panel.curveAxis or 0
  local drawn = curved.curvature(width, height, curve, axis)
  if drawn == 0 then
    return offset
  end
  local across, along = math.abs(math.cos(axis)), math.abs(math.sin(axis))
  -- The grid is divided once across for a vertical or horizontal axis, and both ways for a tilted one.
  local divisions = if across < 1e-6 or along < 1e-6 then 32 else 16
  local cell = (across * width + along * height) / divisions
  local radius = 1 / math.abs(drawn)
  return offset + radius * (1 - math.cos(math.abs(drawn) * cell / 2))
end

local function intersect(clip: { number }, node: records.Node): { number }
  return {
    math.max(clip[1], node.x),
    math.max(clip[2], node.y),
    math.min(clip[3], node.x + node.width),
    math.min(clip[4], node.y + node.height),
  }
end

-- Whether a node lies wholly outside a clip, such as a row scrolled out of view. Its content lies within it, so its
-- subtree draws nothing and is neither recorded nor packed.
local function outside(clip: { number }, node: records.Node): boolean
  return node.x >= clip[3] or node.y >= clip[4] or node.x + node.width <= clip[1] or node.y + node.height <= clip[2]
end

function pack.new(): Packed
  return {
    boxes = {},
    count = 0,
    glyphs = {},
    glyphCounts = {},
    glyphPages = {},
    glyphSlots = {},
    images = {},
    volumes = {},
    spans = {},
    pool = {},
    own = 0,
    basis = nil,
    centre = lovr.math.newMat4(),
    settings = nil,
    faded = nil,
    uploaded = { boxes = nil, images = nil, glyphs = {} },
  }
end

local function opacityOf(panel: records.Panel): number
  return (if panel.fade then math.clamp(panel.fade.value, 0, 1) else 1) * math.clamp(panel.opacity.value, 0, 1)
end

-- Whether the packed drawing still shows the panel, but for the nodes in the panel's `redrawn`. A new theme draws
-- through a new layout, which `unpacked` covers.
function pack.current(packed: Packed, panel: records.Panel, theme: uiHost.Theme, epoch: number): boolean
  local basis = packed.basis
  return basis ~= nil
    and not panel.unpacked
    and not basis.passing
    and basis.epoch == epoch
    and basis.opacity == opacityOf(panel)
    and basis.lift == pack.contentLift(panel, theme)
end

local function color(target: { number }, at: number, value: uiHost.Color): ()
  target[at], target[at + 1], target[at + 2], target[at + 3] = value[1], value[2], value[3], value[4] or 1
end

local function faded(value: uiHost.Color, opacity: number): uiHost.Color
  if opacity >= 1 then
    return value
  end
  return { value[1], value[2], value[3], (value[4] or 1) * opacity }
end

-- Records stale visuals and writes primitives into the packed lists in tree order. With `nodes`, writes only those, each
-- with what is in it, over what they drew before. Answers whether the lists now show the panel, which they do not once a
-- node draws more or less than its place holds, and whether a glyph is still being generated.
local function write(
  packed: Packed,
  panel: records.Panel,
  env: records.Environment,
  visuals: record.Visuals,
  glyphs: Glyphs,
  nodes: { records.Node }?
): (boolean, boolean)
  local boxes, images, volumes, spans, pool = packed.boxes, packed.images, packed.volumes, packed.spans, packed.pool
  local glyphCounts, glyphPages, glyphSlots = packed.glyphCounts, packed.glyphPages, packed.glyphSlots
  local boxCount, glyphCount, imageCount, volumeCount, spanCount = 0, 0, 0, 0, 0
  local fits, waiting = true, false
  local tokens = env.theme()
  local contentOffset = pack.contentLift(panel, tokens)
  local edgeWidth = tokens.sizes.edge

  local function glyph(
    placement: Glyph,
    x: number,
    baseline: number,
    size: number,
    z: number,
    tint: uiHost.Color,
    clip: { number }
  ): ()
    local page = placement.page
    glyphCount += 1
    local index: number
    if nodes then
      if glyphPages[glyphCount] ~= page then
        fits = false
        return
      end
      index = glyphSlots[glyphCount]
    else
      index = glyphCounts[page] or 0
      glyphCounts[page] = index + 1
      glyphPages[glyphCount], glyphSlots[glyphCount] = page, index
    end
    local data = packed.glyphs[page]
    if not data then
      data = {}
      packed.glyphs[page] = data
    end
    local slot = index * shader.GLYPH_SLOTS * 4
    data[slot + 1], data[slot + 2] = x + placement.left * size, baseline - placement.top * size
    data[slot + 3], data[slot + 4] = placement.width * size, placement.height * size
    data[slot + 5], data[slot + 6], data[slot + 7], data[slot + 8] =
      placement.u0, placement.v0, placement.u1, placement.v1
    color(data, slot + 9, tint)
    data[slot + 13], data[slot + 14], data[slot + 15], data[slot + 16] = clip[1], clip[2], clip[3], clip[4]
    data[slot + 17], data[slot + 18], data[slot + 19], data[slot + 20] = z, 0, 0, 0
  end

  local function emit(
    primitives: { records.Primitive },
    originX: number,
    originY: number,
    surface: number,
    parentSurface: number,
    clip: { number },
    opacity: number,
    kind: string
  ): ()
    for index, primitive in primitives do
      local step = (index - 1) * PRIMITIVE_STEP
      if primitive.kind == 'box' then
        local top = surface + primitive.offset + step
        local depth = if primitive.side then primitive.depth or math.max(top - parentSurface, 0) else 0
        local slot = boxCount * shader.SLOTS * 4
        boxes[slot + 1], boxes[slot + 2] = originX + primitive.x, originY + primitive.y
        boxes[slot + 3], boxes[slot + 4] = primitive.width, primitive.height
        boxes[slot + 5], boxes[slot + 6], boxes[slot + 7], boxes[slot + 8] =
          top, depth, primitive.radius, primitive.border
        color(boxes, slot + 9, faded(primitive.fill, opacity))
        color(boxes, slot + 13, faded(primitive.borderColor, opacity))
        color(boxes, slot + 17, faded(primitive.side or primitive.fill, opacity))
        boxes[slot + 21], boxes[slot + 22], boxes[slot + 23], boxes[slot + 24] = clip[1], clip[2], clip[3], clip[4]
        boxes[slot + 25], boxes[slot + 26], boxes[slot + 27], boxes[slot + 28] =
          if primitive.edges then edgeWidth else 0, primitive.rotation, 0, 0
        boxCount += 1
      elseif primitive.kind == 'image' then
        imageCount += 1
        images[imageCount] = {
          source = primitive.source,
          x = originX + primitive.x,
          y = originY + primitive.y,
          width = primitive.width,
          height = primitive.height,
          z = surface + contentOffset + primitive.offset + step,
          tint = faded(primitive.tint, opacity),
          clip = clip,
        }
      elseif primitive.kind == 'volume' then
        local x, y = originX + primitive.x, originY + primitive.y
        local inside = x >= clip[1]
          and y >= clip[2]
          and x + primitive.width <= clip[3]
          and y + primitive.height <= clip[4]
        if inside and not primitive.failed then
          volumeCount += 1
          volumes[volumeCount] = {
            primitive = primitive,
            x = x,
            y = y,
            width = primitive.width,
            height = primitive.height,
            z = surface + primitive.offset + step,
            opacity = opacity,
            kind = kind,
          }
        end
      else
        local tint = faded(primitive.color, opacity)
        local z = surface + contentOffset + primitive.offset + step
        local left = originX + primitive.x
        for _, line in primitive.lines do
          local baseline = originY + primitive.y + line.baseline
          for _, shaped in line.glyphs do
            local placement, pending = glyphs(shaped.face, shaped.id)
            waiting = waiting or pending == true
            if placement then
              glyph(placement, left + shaped.x + shaped.xOffset, baseline + shaped.yOffset, shaped.size, z, tint, clip)
            end
          end
        end
      end
    end
  end

  local function visit(node: records.Node, clip: { number }, inherited: number): ()
    if outside(clip, node) then
      return
    end
    local primitives = node.primitives or record.run(node, env, visuals)
    node.primitives = primitives
    local channel = node.channels.opacity
    local opacity = inherited * (if channel then math.clamp(channel.value, 0, 1) else 1)
    if opacity <= 0.005 then
      return
    end
    local span: Span
    if nodes then
      span = spans[node]
      if span == nil then
        fits = false
        return
      end
    else
      spanCount += 1
      span = pool[spanCount] or {} :: any
      pool[spanCount], spans[node] = span, span
    end
    span.clip, span.opacity = clip, inherited
    span.boxes, span.glyphs, span.images, span.volumes = boxCount, glyphCount, imageCount, volumeCount
    emit(primitives, node.x, node.y, node.z, node.z - node.elevation - node.lift, clip, opacity, node.kind.name)
    -- A node focused by traversal shows a ring in the accent colour just outside its box. Focus from a pointer press
    -- shows none, in the manner of the web's focus-visible.
    if node.host.focusVisible then
      local margin = tokens.sizes.headerRule * 1.5
      local ring = tokens.sizes.headerRule
      local slot = boxCount * shader.SLOTS * 4
      boxes[slot + 1], boxes[slot + 2] = node.x - margin, node.y - margin
      boxes[slot + 3], boxes[slot + 4] = node.width + margin * 2, node.height + margin * 2
      boxes[slot + 5], boxes[slot + 6] = node.z + contentOffset * 2 + #primitives * PRIMITIVE_STEP, 0
      boxes[slot + 7], boxes[slot + 8] = tokens.radii.control + margin, ring
      color(boxes, slot + 9, TRANSPARENT)
      color(boxes, slot + 13, faded(tokens.colors.accent, opacity))
      color(boxes, slot + 17, TRANSPARENT)
      boxes[slot + 21], boxes[slot + 22], boxes[slot + 23], boxes[slot + 24] = clip[1], clip[2], clip[3], clip[4]
      boxes[slot + 25], boxes[slot + 26], boxes[slot + 27], boxes[slot + 28] = 0, 0, 0, 0
      boxCount += 1
    end
    local childClip = if node.kind.registration.clip then intersect(clip, node) else clip
    for _, child in node.children do
      visit(child, childClip, opacity)
    end
    span.boxesEnd, span.glyphsEnd, span.imagesEnd, span.volumesEnd = boxCount, glyphCount, imageCount, volumeCount
  end

  if nodes then
    for _, node in nodes do
      -- A node without a span lies outside its clip or is transparent, and whatever ends that packs the whole panel.
      local span = spans[node]
      if span then
        local boxesEnd, glyphsEnd, imagesEnd, volumesEnd =
          span.boxesEnd, span.glyphsEnd, span.imagesEnd, span.volumesEnd
        boxCount, glyphCount, imageCount, volumeCount = span.boxes, span.glyphs, span.images, span.volumes
        visit(node, span.clip, span.opacity)
        if
          not fits
          or waiting
          or boxCount ~= boxesEnd
          or glyphCount ~= glyphsEnd
          or imageCount ~= imagesEnd
          or volumeCount ~= volumesEnd
        then
          return false, waiting
        end
      end
    end
    return true, false
  end

  table.clear(glyphCounts)
  table.clear(images)
  table.clear(volumes)
  table.clear(spans)
  local panelOpacity = opacityOf(panel)
  if panel.root then
    visit(panel.root, UNCLIPPED, panelOpacity)
  end
  for _, ghost in panel.ghosts do
    local opacity = panelOpacity * math.clamp(ghost.opacity.value, 0, 1)
    for _, entry in ghost.nodes do
      local clip = entry.clip or UNCLIPPED
      emit(entry.primitives, entry.x, entry.y, entry.z, entry.parentSurface, clip, opacity, 'exiting node')
    end
  end
  -- Entries past this count are left in place and not drawn.
  packed.count, packed.own = boxCount, boxCount
  return true, waiting
end

-- Records stale visuals and packs every visible primitive in tree order, then the ghosts of exiting nodes.
function pack.run(
  panel: records.Panel,
  env: records.Environment,
  visuals: record.Visuals,
  glyphs: Glyphs,
  into: Packed?,
  epoch: number?
): Packed
  local packed: Packed = into or pack.new()
  -- Cleared first, so that a visual that changes the panel while it is packed has it packed again.
  panel.unpacked = false
  table.clear(panel.redrawn)
  -- Set again at the end, so that a run that raises leaves nothing that counts as current.
  packed.basis = nil
  local _, waiting = write(packed, panel, env, visuals, glyphs, nil)
  packed.basis = {
    epoch = epoch or 0,
    opacity = opacityOf(panel),
    lift = pack.contentLift(panel, env.theme()),
    passing = waiting or #panel.ghosts > 0,
  }
  return packed
end

-- Has the packed drawing show the panel, writing no more of it than changed. Answers whether it wrote anything.
function pack.refresh(
  packed: Packed,
  panel: records.Panel,
  env: records.Environment,
  visuals: record.Visuals,
  glyphs: Glyphs,
  epoch: number
): boolean
  if pack.current(packed, panel, env.theme(), epoch) then
    if next(panel.redrawn) == nil then
      return false
    end
    local nodes: { records.Node } = {}
    for node in panel.redrawn do
      table.insert(nodes, node)
    end
    -- As in a run, for a visual that changes the panel or raises.
    table.clear(panel.redrawn)
    local basis = packed.basis
    packed.basis = nil
    if write(packed, panel, env, visuals, glyphs, nodes) then
      packed.basis = basis
      return true
    end
  end
  pack.run(panel, env, visuals, glyphs, packed, epoch)
  return true
end

-- The fingertip proxy is held at the surface it touches until the fingertip is this far through.
local UNCLAMP_DEPTH = 0.02

-- Adds a fingertip proxy: a disc on the surface beneath the fingertip, which grows as the fingertip approaches and
-- takes the accent colour in contact.
function pack.marker(packed: Packed, x: number, y: number, surface: number, depth: number, theme: uiHost.Theme): ()
  if depth < -UNCLAMP_DEPTH then
    return
  end
  local contact = depth <= 0
  local size = if contact then 0.006 else 0.004 + math.clamp(1 - depth / 0.03, 0, 1) * 0.002
  local color = if contact then theme.colors.accent else theme.colors.ink
  local top = surface + math.max(depth, 0) + theme.elevation.contentOffset * 2
  local at = packed.count * shader.SLOTS * 4
  local boxes = packed.boxes
  boxes[at + 1], boxes[at + 2], boxes[at + 3], boxes[at + 4] = x - size / 2, y - size / 2, size, size
  boxes[at + 5], boxes[at + 6], boxes[at + 7], boxes[at + 8] = top, 0, size / 2, size * 0.18
  boxes[at + 9], boxes[at + 10], boxes[at + 11], boxes[at + 12] = color[1], color[2], color[3], 0.35
  boxes[at + 13], boxes[at + 14], boxes[at + 15], boxes[at + 16] = color[1], color[2], color[3], 1
  boxes[at + 17], boxes[at + 18], boxes[at + 19], boxes[at + 20] = color[1], color[2], color[3], 1
  boxes[at + 21], boxes[at + 22], boxes[at + 23], boxes[at + 24] =
    UNCLIPPED[1], UNCLIPPED[2], UNCLIPPED[3], UNCLIPPED[4]
  boxes[at + 25], boxes[at + 26], boxes[at + 27], boxes[at + 28] = 0, 0, 0, 0
  packed.count += 1
end

return pack
