-- Draws a depth-tested accent outline with contrasting edges around a flat or curved panel.

local curved = require './curved-surface'
local geometry = require './rounded-geometry'
local passState = require './pass-state'
local theme = require '@lunette-contracts/theme'

local outline = {}

export type Cache = { key: string, accent: Mesh, edges: Mesh }
export type Contour = {
  read bounds: geometry.Bounds,
  read profile: geometry.Profile,
  -- Space for an existing border outside the contour, in panel metres.
  read margin: number,
  -- Elevation along the surface normal, in panel metres.
  read elevation: number,
}

-- Keep an angular width at distance, with a near floor and a cap for small panels. Round up in small steps so
-- head motion within a step keeps the meshes.
local function width(pass: Pass, surface: curved.Surface, pose: Mat4, worldCentre: vector): number
  local distance = 0
  local eye = lovr.math.mat4()
  for view = 1, pass:getViewCount() do
    pass:getViewPose(view, eye, false)
    distance = math.max(distance, vector.magnitude(worldCentre - vector.pack(eye:getPosition())))
  end
  local scale = math.min(pose:getScale())
  local metres = math.ceil(math.max(0.012, distance * 0.006) / 0.002) * 0.002
  return math.min(metres / scale, math.min(surface.width, surface.height) * 0.08)
end

local function buildMesh(vertices: { { number } }, indices: { number }): Mesh
  local mesh = lovr.graphics.newMesh(#vertices)
  local ok, failure = pcall(function(): ()
    mesh:setVertices(vertices)
    mesh:setIndices(indices)
  end)
  if not ok then
    mesh:release()
    error(failure, 0)
  end
  return mesh
end

local function appendBand(
  vertices: { { number } },
  indices: { number },
  surface: curved.Surface,
  contour: Contour,
  offset: number,
  thickness: number
): ()
  local bounds, profile = geometry.outset(contour.bounds, contour.profile, offset)
  local points, triangles = geometry.ring(bounds, profile, thickness)
  local function append(polygon: geometry.Polygon): ()
    local strip, stripIndices = geometry.triangles(polygon)
    local first = #vertices
    for _, point in strip do
      local u, v = curved.panelOf(surface, point[1], point[2])
      local x, y, z, nx, ny, nz = curved.point(surface, u, v)
      local elevation = contour.elevation
      vertices[#vertices + 1] = { x + nx * elevation, y + ny * elevation, z + nz * elevation, nx, ny, nz, 0, 0 }
    end
    for index = 1, #stripIndices, 3 do
      indices[#indices + 1] = first + stripIndices[index]
      indices[#indices + 1] = first + stripIndices[index + 2]
      indices[#indices + 1] = first + stripIndices[index + 1]
    end
  end

  -- A common strip grid on the cylinder keeps the three bands joined as they bend.
  local step = math.pi / 32 / math.abs(surface.curve)
  for index = 1, #triangles, 3 do
    local polygon: { geometry.Point } = {}
    local left: number, right: number, bottom: number, top: number = math.huge, -math.huge, math.huge, -math.huge
    for vertex = index, index + 2 do
      local point = points[triangles[vertex]]
      local a, b = curved.bendOf(surface, point[1], point[2])
      polygon[#polygon + 1] = { x = a, y = b }
      left, right = math.min(left, a) :: number, math.max(right, a) :: number
      bottom, top = math.min(bottom, b) :: number, math.max(top, b) :: number
    end
    if surface.curve == 0 then
      append(polygon)
    elseif left < right and bottom < top then
      for cell = math.floor(left / step), math.ceil(right / step) - 1 do
        append(geometry.clip(polygon, { x = cell * step, y = bottom, width = step, height = top - bottom }))
      end
    end
  end
end

local function make(key: string, surface: curved.Surface, contour: Contour, thickness: number): Cache
  local edge = thickness / 2
  local vertices: { { number } } = {}
  local indices: { number } = {}
  appendBand(vertices, indices, surface, contour, contour.margin + edge, thickness)
  local accent = buildMesh(vertices, indices)
  table.clear(vertices)
  table.clear(indices)
  local ok, result = pcall(function(): Mesh
    appendBand(vertices, indices, surface, contour, contour.margin, edge)
    appendBand(vertices, indices, surface, contour, contour.margin + edge + thickness, edge)
    return buildMesh(vertices, indices)
  end)
  if not ok then
    accent:release()
    error(result, 0)
  end
  return { key = key, accent = accent, edges = result }
end

function outline.release(cache: Cache?): ()
  if cache then
    cache.accent:release()
    cache.edges:release()
  end
end

local function submit(pass: Pass, cache: Cache, pose: Mat4, colors: theme.Colors, opacity: number): ()
  pass:setShader()
  pass:setMaterial(nil)
  pass:setCullMode 'none'
  pass:setDepthTest 'gequal'
  pass:setDepthWrite(opacity == 1)
  pass:setBlendMode('alpha', 'alphamultiply')
  local accent, edge = colors.accent, colors.accentInk
  pass:setColor(edge[1], edge[2], edge[3], opacity)
  pass:draw(cache.edges, pose)
  pass:setColor(accent[1], accent[2], accent[3], opacity)
  pass:draw(cache.accent, pose)
end

-- The pose uses the caller's pass transform. The centre is in runtime space for measuring distance to the pass views.
function outline.draw(
  pass: Pass,
  cache: Cache?,
  surface: curved.Surface,
  contour: Contour,
  pose: Mat4,
  worldCentre: vector,
  colors: theme.Colors,
  opacity: number
): Cache?
  if opacity <= 0 or surface.width <= 0 or surface.height <= 0 then
    outline.release(cache)
    return nil
  end
  local thickness = width(pass, surface, pose, worldCentre)
  if thickness <= 0 then
    outline.release(cache)
    return nil
  end
  local key = geometry.key(contour.bounds, contour.profile, nil, thickness)
    .. string.pack(
      '<dddddd',
      surface.width,
      surface.height,
      surface.curve,
      surface.axis,
      contour.margin,
      contour.elevation
    )
  local held = if cache and cache.key == key then cache else make(key, surface, contour, thickness)
  local ok, failure = pcall(passState.withRestore, pass, submit, pass, held, pose, colors, opacity)
  if not ok then
    if held ~= cache then
      outline.release(held)
    end
    error(failure, 0)
  end
  if held ~= cache then
    outline.release(cache)
  end
  return held
end

return outline
