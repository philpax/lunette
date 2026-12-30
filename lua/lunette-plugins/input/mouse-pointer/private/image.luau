-- Draws the cursor image that a client requested at the cursor's point, facing the head. The image is sized in the
-- hovered panel's metres per surface pixel, so it keeps the scale of the window's content as a desktop cursor does,
-- its up follows the panel's, and its hotspot sits at the point.
local clientPixels = require '@lunette-plugins/graphics/client-pixels'
local passState = require '@lunette-plugins/graphics/pass-state'
local appearance = require './appearance'

local image = {}

-- The image's quad. Its mesh carries the crop in its texture coordinates and is rebuilt when the crop changes.
export type State = {
  mesh: Mesh?,
  meshCrop: string?,
}

function image.new(): State
  return { mesh = nil, meshCrop = nil }
end

function image.release(state: State): ()
  local mesh = state.mesh
  state.mesh, state.meshCrop = nil, nil
  if mesh then
    mesh:release()
  end
end

local function cropMesh(state: State, x: number, y: number, width: number, height: number): Mesh
  local key = `{x},{y},{width},{height}`
  local current = state.mesh
  if current and state.meshCrop == key then
    return current
  end
  local right, bottom = x + width, y + height
  local vertices = {
    { -0.5, 0.5, 0, 0, 0, 1, x, y },
    { -0.5, -0.5, 0, 0, 0, 1, x, bottom },
    { 0.5, 0.5, 0, 0, 0, 1, right, y },
    { 0.5, -0.5, 0, 0, 0, 1, right, bottom },
  }
  local made = lovr.graphics.newMesh(#vertices)
  local ok, failure = pcall(function(): ()
    made:setVertices(vertices)
    made:setIndices { 1, 2, 3, 3, 2, 4 }
  end)
  if not ok then
    made:release()
    error(failure, 0)
  end
  image.release(state)
  state.mesh, state.meshCrop = made, key
  return made
end

-- Draws `shown` with its hotspot at `at`, facing `origin`, at `scale` metres per surface pixel, with its up along
-- `up` where `up` does not point at the head.
function image.draw(
  state: State,
  pass: Pass,
  shown: appearance.Image,
  at: vector,
  origin: vector,
  scale: number,
  up: vector,
  shaders: clientPixels.Shaders
): ()
  local texture = shown.texture
  local toward = origin - at
  if not texture or vector.magnitude(toward) <= 0 then
    return
  end
  local shader = shaders.choose(shown.opaque)
  if not shader then
    return
  end
  -- The quad samples half a texel inside the crop's edges, because the default sampler repeats the texture, and
  -- filtering at an edge would blend in the opposite edge's pixels.
  local crop = shown.crop
  local textureWidth, textureHeight = texture:getDimensions()
  local insetX = if textureWidth > 0 then math.min(0.5 / textureWidth, crop.width / 2) else 0
  local insetY = if textureHeight > 0 then math.min(0.5 / textureHeight, crop.height / 2) else 0
  local mesh = cropMesh(state, crop.x + insetX, crop.y + insetY, crop.width - 2 * insetX, crop.height - 2 * insetY)
  local width, height = shown.width * scale, shown.height * scale
  -- `target` turns +Z from the second point toward the first, so the quad faces the head. An up along the line of
  -- sight cannot orient it, so the world's up does, or its depth axis straight up or down.
  local facing = vector.normalize(toward)
  local aligned = vector.magnitude(vector.cross(up, facing)) > 1e-3
  local fallback = if math.abs(facing.y) > 0.999 then vector.pack(0, 0, -1) else vector.pack(0, 1, 0)
  local pose = lovr.math
    .newMat4()
    :target(at, at - toward, if aligned then up else fallback)
    :translate(width / 2 - shown.hotspotX * scale, shown.hotspotY * scale - height / 2, 0)
    :scale(width, height, 1)
  passState.withRestore(pass, function()
    pass:setDepthTest()
    pass:setDepthWrite(false)
    pass:setColor(1, 1, 1, 1)
    pass:setBlendMode('alpha', 'premultiplied')
    pass:setShader(shader)
    pass:setMaterial(texture)
    pass:draw(mesh, pose)
  end)
end

return image
