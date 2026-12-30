-- Drawing uses panel state and callbacks supplied by the host to avoid a dependency cycle.

local lunette = require '@lunette'
local vocabulary = require '@lunette-contracts/vocabulary'
local appearance = require './appearance'
local shape = require './shape'
local silhouette = require './silhouette'
local frame = require './frame'
local geometry = require '@lunette-plugins/graphics/rounded-geometry'
local passState = require '@lunette-plugins/graphics/pass-state'
local children = require './children'
local curved = require '@lunette-plugins/graphics/curved-surface'
local panelOutline = require '@lunette-plugins/graphics/panel-outline'

local draw = {}

export type Source =
  { read kind: 'window', read source: lunette.Window }
  | { read kind: 'monitor', read source: lunette.Monitor }

-- The part of a texture a panel shows, as fractions of the texture's size.
export type Crop = { read x: number, read y: number, read width: number, read height: number }

export type Outline = {
  width: number?,
  height: number?,
  radius: number?,
  curve: number?,
  curveAxis: number?,
  headerHeight: number?,
  headerRadius: number?,
  thickness: number?,
  mesh: Mesh?,
  -- Where the outline is drawn, which every draw writes again.
  pose: Mat4,
}
export type Drawable = {
  read pose: Mat4,
  read width: number,
  read height: number,
  read curve: number,
  read curveAxis: number,
  read title: string?,
  read highlighted: boolean,
  read granted: boolean?,
  read frame: frame.Record?,
  contour: silhouette.Cache?,
  mesh: Mesh?,
  meshKey: string?,
  meshCurve: number?,
  meshCurveAxis: number?,
  meshTransform: string?,
  meshCrop: Crop?,
  outline: Outline?,
  selectionOutline: panelOutline.Cache?,
  childMeshes: children.Cache?,
} & Source

type CaptureTransform =
  'normal'
  | 'undefined'
  | 'rot90'
  | 'rot180'
  | 'rot270'
  | 'flipped'
  | 'flipped90'
  | 'flipped180'
  | 'flipped270'

-- `wl_output.transform` describes an orientation as an optional flip around the vertical axis followed by
-- counter-clockwise quarter turns.
type Orientation = { read flipped: boolean, read turns: number }

local ORIENTATIONS: { [CaptureTransform]: Orientation } = {
  undefined = { flipped = false, turns = 0 },
  normal = { flipped = false, turns = 0 },
  rot90 = { flipped = false, turns = 1 },
  rot180 = { flipped = false, turns = 2 },
  rot270 = { flipped = false, turns = 3 },
  flipped = { flipped = true, turns = 0 },
  flipped90 = { flipped = true, turns = 1 },
  flipped180 = { flipped = true, turns = 2 },
  flipped270 = { flipped = true, turns = 3 },
}

-- Where a point of the upright picture lies in a frame captured with an orientation.
local function orientUv(u: number, v: number, orientation: Orientation): (number, number)
  if orientation.flipped then
    u = 1 - u
  end
  for _ = 1, orientation.turns do
    u, v = v, 1 - u
  end
  return u, v
end

local FULL_CROP: Crop = { x = 0, y = 0, width = 1, height = 1 }

local function isFull(crop: Crop): boolean
  return crop.x == 0 and crop.y == 0 and crop.width == 1 and crop.height == 1
end

local function sameCrop(first: Crop?, second: Crop): boolean
  return first ~= nil
    and first.x == second.x
    and first.y == second.y
    and first.width == second.width
    and first.height == second.height
end

local function buildMesh(vertices: { { number } }, indices: { number }): Mesh
  local made = lovr.graphics.newMesh(#vertices)
  local ok, failure = pcall(function(): ()
    made:setVertices(vertices)
    made:setIndices(indices)
  end)
  if not ok then
    pcall(function(): ()
      made:release()
    end)
    error(failure, 0)
  end
  return made
end

local function contentMesh(target: Drawable, transform: CaptureTransform, crop: Crop, style: appearance.Style): Mesh
  local bounds, profile, polygon, rounded = silhouette.get(target, style)
  local contour = target.contour
  if
    target.mesh
    and contour
    and target.meshKey == contour.key
    and target.meshCurve == target.curve
    and target.meshCurveAxis == target.curveAxis
    and target.meshTransform == transform
    and sameCrop(target.meshCrop, crop)
  then
    return target.mesh
  end
  local key = if contour and contour.key then contour.key else geometry.key(bounds, profile)
  local vertices: { { number } }
  local indices: { number }
  if rounded then
    vertices, indices = shape.rounded(target.width, target.height, target.curve, target.curveAxis, polygon)
  elseif target.curve ~= 0 then
    vertices, indices = shape.arc(target.width, target.height, target.curve, target.curveAxis, shape.SEGMENTS)
  else
    local w, h = target.width / 2, target.height / 2
    vertices = {
      { -w, h, 0, 0, 0, 1, 0, 0 },
      { -w, -h, 0, 0, 0, 1, 0, 1 },
      { w, h, 0, 0, 0, 1, 1, 0 },
      { w, -h, 0, 0, 0, 1, 1, 1 },
    }
    indices = { 1, 2, 3, 3, 2, 4 }
  end
  local orientation = ORIENTATIONS[transform]
  for _, vertex in vertices do
    local u, v = orientUv(vertex[7], vertex[8], orientation)
    vertex[7], vertex[8] = crop.x + u * crop.width, crop.y + v * crop.height
  end
  local made = buildMesh(vertices, indices)
  local previous = target.mesh
  target.mesh, target.meshKey = made, key
  target.meshCurve, target.meshCurveAxis = target.curve, target.curveAxis
  target.meshTransform, target.meshCrop = transform, crop
  if previous then
    previous:release()
  end
  return made
end

-- Draws a panel's own content, without the children of a window.
local function drawSurface(
  target: Drawable,
  pass: Pass,
  style: appearance.Style,
  pose: Mat4,
  texture: Texture,
  shader: Shader,
  transform: CaptureTransform,
  crop: Crop
): ()
  pass:setBlendMode('alpha', 'premultiplied')
  pass:setShader(shader)
  pass:setMaterial(texture)
  local transformed = transform ~= 'normal' and transform ~= 'undefined'
  if target.curve ~= 0 or transformed or silhouette.radius(target, style) > 0 or not isFull(crop) then
    pass:draw(contentMesh(target, transform, crop, style), pose)
    return
  end
  local previous = target.mesh
  target.mesh, target.meshKey, target.meshCurveAxis = nil, nil, nil
  if previous then
    previous:release()
  end
  pass:plane(lovr.math.mat4(pose):scale(target.width, target.height, 1), 'fill', 1, 1)
end

-- A window's popups and subsurfaces are drawn with it, those below its own surface first, and are clipped
-- to its silhouette as its picking is.
function draw.content(
  target: Drawable,
  pass: Pass,
  style: appearance.Style,
  contentShader: (boolean) -> Shader?,
  at: Mat4?
): boolean
  local pose = at or target.pose
  local texture: Texture | false
  local opaque = true
  local transform: CaptureTransform = 'normal'
  local crop = FULL_CROP
  local described: Source = target
  local list: { lunette.ChildSurface } = {}
  local windowWidth, windowHeight = 0, 0
  if described.kind == 'window' then
    local window = described.source
    texture = window:getTexture()
    opaque = window.opaque
    local x, y, width, height = window:getSourceCrop()
    crop = { x = x, y = y, width = width, height = height }
    list = window:getChildSurfaces()
    windowWidth, windowHeight = window.width, window.height
  else
    texture = described.source:getTexture()
    local captured = described.source.frameTransform
    if captured ~= nil then
      transform = captured
    end
  end
  if not texture then
    draw.clearChildren(target)
    return false
  end

  local sampled: Texture = texture
  local shader = contentShader(opaque)
  if not shader then
    draw.clearChildren(target)
    return false
  end
  if #list == 0 then
    draw.clearChildren(target)
    passState.withRestore(pass, drawSurface, target, pass, style, pose, sampled, shader, transform, crop)
    return true
  end
  local cache: children.Cache = target.childMeshes or {}
  target.childMeshes = cache
  local drawn: { number } = {}
  passState.withRestore(pass, function(): ()
    pass:setBlendMode('alpha', 'premultiplied')
    local bounds, profile, polygon = silhouette.get(target, style)
    local contour = target.contour
    local drawing: children.Drawing = {
      target = target,
      pose = pose,
      polygon = polygon,
      shapeKey = if contour and contour.key then contour.key else geometry.key(bounds, profile),
      windowWidth = windowWidth,
      windowHeight = windowHeight,
      cache = cache,
      shader = contentShader,
      newMesh = buildMesh,
    }
    children.draw(pass, drawing, list, true, drawn)
    drawSurface(target, pass, style, pose, sampled, shader, transform, crop)
    children.draw(pass, drawing, list, false, drawn)
  end)
  children.prune(cache, drawn)
  return true
end

-- Draws the source and its children with the border that the panel draws in place, or a labelled silhouette when no frame
-- is available.
function draw.at(
  target: Drawable,
  pass: Pass,
  pose: Mat4,
  scale: number,
  opacity: number,
  paint: appearance.Paint,
  bordered: boolean,
  contentShader: (boolean) -> Shader?
): ()
  passState.withRestore(pass, function(): ()
    local at = lovr.math.mat4(pose):scale(scale, scale, scale)
    if bordered then
      draw.border(target, pass, paint.style, at, opacity)
    end
    pass:setCullMode 'none'
    pass:setColor(1, 1, 1, opacity)
    if draw.content(target, pass, paint.style, contentShader, at) then
      return
    end
    local colors = paint.theme.colors
    local fill, ink = colors.sunken, colors.ink
    pass:setShader()
    pass:setMaterial(nil)
    pass:setBlendMode('alpha', 'alphamultiply')
    pass:setColor(fill[1], fill[2], fill[3], (fill[4] or 1) * opacity)
    pass:draw(contentMesh(target, 'normal', FULL_CROP, paint.style), at)
    local name = if target.kind == 'window' then target.source.title else target.source.name
    local title = target.title or name
    if title and title ~= '' then
      local font = lovr.graphics.getDefaultFont()
      local size =
        math.min(target.height * 0.18 / font:getHeight(), target.width * 0.85 / math.max(font:getWidth(title), 1e-6))
      pass:setFont(font)
      pass:setColor(ink[1], ink[2], ink[3], (ink[4] or 1) * opacity)
      pass:text(title, lovr.math.mat4(at):translate(0, 0, 0.001):scale(size, size, size), 0, 'center', 'middle')
    end
  end)
end

-- Releases the meshes of a panel's children.
function draw.clearChildren(target: { childMeshes: children.Cache? }): ()
  local cache = target.childMeshes
  target.childMeshes = nil
  if cache then
    children.prune(cache, nil)
  end
end

local function drawOutline(pass: Pass, mesh: Mesh, pose: Mat4, color: { read [number]: number }, opacity: number): ()
  pass:setShader()
  pass:setMaterial(nil)
  pass:setCullMode 'none'
  pass:setDepthTest 'gequal'
  pass:setDepthWrite(color[4] * opacity == 1)
  pass:setColor(color[1], color[2], color[3], color[4] * opacity)
  pass:draw(mesh, pose)
end

local function headerOf(target: Drawable): vocabulary.FrameStyle?
  local attachment = target.frame
  return if attachment and frame.joined(attachment) then attachment.style else nil
end

-- A joined header extends the contour below the panel and supplies its lower corners.
local function contourOf(
  width: number,
  height: number,
  radius: number,
  headerHeight: number,
  headerRadius: number
): (geometry.Bounds, geometry.Profile)
  local bodyBounds = { x = 0, y = 0, width = width, height = height }
  local body = geometry.profile(bodyBounds, geometry.uniform(radius))
  if headerHeight == 0 then
    return bodyBounds, body
  end
  local bottom =
    geometry.profile({ x = 0, y = 0, width = width, height = headerHeight }, geometry.uniform(headerRadius))
  return { x = 0, y = 0, width = width, height = height + headerHeight }, {
    topLeft = body.topLeft,
    topRight = body.topRight,
    bottomRight = bottom.bottomRight,
    bottomLeft = bottom.bottomLeft,
  }
end

-- Draws the border around the panel in place, or around a drawing of it at another transform.
function draw.border(target: Drawable, pass: Pass, style: appearance.Style, at: Mat4?, opacity: number?): ()
  local header = headerOf(target)
  local color = if header
    then header.borderColor
    else if target.highlighted then style.borderHighlightColor else style.borderColor
  local thickness = if header then header.borderThickness else style.borderThickness
  if thickness == 0 then
    draw.clearOutline(target)
    return
  end
  local radius = if target.granted then 0 else silhouette.radius(target, style)
  local headerHeight, headerRadius =
    if header then header.headerHeight else 0, if header then header.headerRadius else 0
  local cache: Outline = target.outline or { pose = lovr.math.newMat4() }
  target.outline = cache
  if
    not cache.mesh
    or cache.width ~= target.width
    or cache.height ~= target.height
    or cache.radius ~= radius
    or cache.curve ~= target.curve
    or cache.curveAxis ~= target.curveAxis
    or cache.headerHeight ~= headerHeight
    or cache.headerRadius ~= headerRadius
    or cache.thickness ~= thickness
  then
    local bounds, profile = contourOf(target.width, target.height, radius, headerHeight, headerRadius)
    local points, triangles = geometry.ring(bounds, profile, thickness)
    local vertices, indices =
      shape.mapTriangles(target.width, target.height, target.curve, target.curveAxis, points, triangles)
    local made = buildMesh(vertices, indices)
    local previous = cache.mesh
    cache.width, cache.height, cache.radius, cache.curve = target.width, target.height, radius, target.curve
    cache.curveAxis = target.curveAxis
    cache.headerHeight, cache.headerRadius, cache.thickness, cache.mesh = headerHeight, headerRadius, thickness, made
    if previous then
      previous:release()
    end
  end
  local depth = if header then header.borderDepth else style.borderDepth
  cache.pose:set(at or target.pose):translate(0, 0, -depth)
  passState.withRestore(pass, drawOutline, pass, cache.mesh :: Mesh, cache.pose, color, opacity or 1)
end

function draw.clearOutline(target: { outline: Outline? }): ()
  local cache = target.outline
  target.outline = nil
  if cache and cache.mesh then
    cache.mesh:release()
  end
end

function draw.selection(target: Drawable, pass: Pass, paint: appearance.Paint, chrome: boolean, worldCentre: vector): ()
  local header = headerOf(target)
  local style = paint.style
  local radius = if target.granted then 0 else silhouette.radius(target, style)
  -- A header that the border does not join, such as a curved panel's, stands apart with square corners. The outline
  -- goes around it all the same.
  local attachment = target.frame
  local apart = if header == nil and attachment and attachment.live then attachment.style else nil
  local bounds, profile = contourOf(
    target.width,
    target.height,
    radius,
    if header then header.headerHeight elseif apart then apart.headerHeight + (apart.headerGap or 0) else 0,
    if header then header.headerRadius else 0
  )
  target.selectionOutline = panelOutline.draw(
    pass,
    target.selectionOutline,
    curved.surface(target.width, target.height, target.curve, target.curveAxis),
    {
      bounds = bounds,
      profile = profile,
      margin = math.max(0, if header then header.borderThickness elseif chrome then style.borderThickness else 0),
      elevation = 0,
    },
    target.pose,
    worldCentre,
    paint.theme.colors,
    1
  )
end

function draw.clearSelection(target: { selectionOutline: panelOutline.Cache? }): ()
  local held = target.selectionOutline
  target.selectionOutline = nil
  panelOutline.release(held)
end

-- Chrome titles remain separate from a target-owned joined outline.
function draw.chrome(target: Drawable, pass: Pass, style: appearance.Style, font: Font)
  local title: string? = target.title
  if not title then
    title = if target.kind == 'window' then target.source.title else target.source.name
  end
  if title then
    pass:setColor(style.titleColor[1], style.titleColor[2], style.titleColor[3], style.titleColor[4])
    local above = lovr.math
      .mat4(target.pose)
      :translate(0, target.height / 2 + style.titleMargin + style.titleHeight / 2, 0)
      :scale(vector.pack(style.titleHeight / font:getHeight()))
    pass:text(title, above, 0, 'center', 'middle')
  end
  pass:setColor(1, 1, 1, 1)
end

return draw
