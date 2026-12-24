-- Fixed indexed surfaces; curtain displacement and shading stay on the GPU.
local config = require '../../config'

local geometry = {}
export type Data = { read vertices: { { number } }, read indices: { number } }
export type Surfaces = { read sky: Data, read curtain: Data, read wisps: Data, read stars: Data }

local tessellation = {
  low = { segments = 64, vertical = 6 },
  standard = { segments = 128, vertical = 8 },
  high = { segments = 192, vertical = 12 },
}
-- Fragments that drift away from the curtains. Each is one quad whose shader derives its whole life from its index.
local WISPS = 64
-- The stars that the strongest treble burst lights. A third of them shine without one.
local STARS = 180
local grid: (number, number, (number, number) -> vector) -> Data
local quads: (number, ((number) -> { number })?) -> Data
local stars: (number) -> Data

function geometry.build(settings: config.Settings): Surfaces
  local quality = tessellation[settings.quality]
  local sky = grid(quality.segments, 24, function(u: number, v: number): vector
    local longitude, latitude = u * 2 * math.pi, (v - 0.5) * math.pi
    local radial = math.cos(latitude) * settings.distance
    return vector.pack(
      math.sin(longitude) * radial,
      math.sin(latitude) * settings.distance,
      math.cos(longitude) * radial
    )
  end)
  local curtain = grid(quality.segments, quality.vertical, function(_u: number, _v: number): vector
    -- The shader derives the position from UV; the default position remains finite for CPU inspection.
    return vector.pack(0, 0, 0)
  end)
  return { sky = sky, curtain = curtain, wisps = quads(WISPS), stars = stars(settings.distance) }
end

grid = function(segments: number, vertical: number, position: (number, number) -> vector): Data
  local vertices: { { number } } = {}
  local indices: { number } = {}
  for row = 0, vertical do
    local v = row / vertical
    for column = 0, segments do
      local u = column / segments
      local point = position(u, v)
      vertices[#vertices + 1] = { point.x, point.y, point.z, 0, 1, 0, u, v }
    end
  end
  for row = 0, vertical - 1 do
    for column = 0, segments - 1 do
      local a = row * (segments + 1) + column + 1
      local b, c, d = a + 1, a + segments + 1, a + segments + 2
      for _, index in { a, c, b, b, c, d } do
        indices[#indices + 1] = index
      end
    end
  end
  return { vertices = vertices, indices = indices }
end

-- The normal's x component carries the quad's index, since the shader has no instance data of its own. `attributes`
-- answers another position and normal for the quad.
quads = function(count: number, attributes: ((number) -> { number })?): Data
  local vertices: { { number } } = {}
  local indices: { number } = {}
  for index = 0, count - 1 do
    local base = #vertices
    local given = if attributes then attributes(index) else { 0, 0, 0, index, 0, 0 }
    for _, corner in { { 0, 0 }, { 1, 0 }, { 0, 1 }, { 1, 1 } } do
      local vertex = table.clone(given)
      vertex[7], vertex[8] = corner[1], corner[2]
      vertices[#vertices + 1] = vertex
    end
    for _, offset in { 1, 3, 2, 2, 3, 4 } do
      indices[#indices + 1] = base + offset
    end
  end
  return { vertices = vertices, indices = indices }
end

-- Stars above the horizon, each a quad at its place in the sky. The normal holds the star's seed, whose range the star
-- shader reads, and its longitude in turns.
stars = function(distance: number): Data
  -- A generator of its own gives every session the same sky.
  local state = 1
  local function random(): number
    state = state * 48271 % 2147483647
    return state / 2147483647
  end
  return quads(STARS, function(_index: number): { number }
    local u, seed = random(), 0.994 + 0.006 * random()
    local longitude, latitude = u * 2 * math.pi, (0.02 + 0.47 * random()) * math.pi
    local radial = math.cos(latitude) * distance
    return {
      math.sin(longitude) * radial,
      math.sin(latitude) * distance,
      math.cos(longitude) * radial,
      seed,
      u,
      0,
    }
  end)
end

return geometry
