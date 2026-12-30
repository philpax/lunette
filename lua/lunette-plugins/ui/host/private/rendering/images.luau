-- Textures for image sources. SVG documents are rasterised natively at the size they are drawn, rounded up to a size
-- class so a small change of size does not rasterise again; files are read once. Textures unused for a while are
-- released.

local lunette = require '@lunette'
local uiHost = require '@lunette-contracts/ui-host'

local images = {}

-- Pixels per metre an SVG is rasterised at: two pixels per millimetre, sharp at arm's length.
local PIXELS_PER_METRE = 2000
-- Size classes step by a quarter, so an image re-rasterises only when its drawn size changes by that much.
local CLASS_STEP = 1.25
local LIMIT = 2048
-- Frames a texture survives without being drawn.
local IDLE_FRAMES = 300

type Entry = { texture: Texture, used: number }

export type Cache = {
  -- By file path, and by document and then size class. A document is long, so no key is built from one.
  files: { [string]: Entry },
  documents: { [string]: { [number]: Entry } },
  frame: number,
}

function images.new(): Cache
  return { files = {}, documents = {}, frame = 0 }
end

local function sizeClass(metres: number): number
  local pixels = math.clamp(metres * PIXELS_PER_METRE, 1, LIMIT)
  local class = 16
  while class < pixels and class < LIMIT do
    class = math.ceil(class * CLASS_STEP)
  end
  return math.min(class, LIMIT)
end

-- The size class of a drawing's width and height as one number.
function images.class(width: number, height: number): number
  return sizeClass(width) * (LIMIT + 1) + sizeClass(height)
end

local function rasterize(data: string, class: number): Texture
  local pixels, w, h = lunette.rasterizeSvg(data, class // (LIMIT + 1), class % (LIMIT + 1))
  local image = lovr.data.newImage(w, h, 'rgba8', lovr.data.newBlob(pixels, 'svg'))
  return lovr.graphics.newTexture(image, { mipmaps = true })
end

-- The texture to draw a source with at a size class. A source that cannot be read or rasterised raises, and the panel's
-- draw reports it.
function images.texture(cache: Cache, source: uiHost.ImageSource, class: number): Texture
  if source.kind == 'texture' then
    return source.texture
  end
  local entry: Entry?
  if source.kind == 'file' then
    entry = cache.files[source.path]
    if not entry then
      entry = { texture = lovr.graphics.newTexture(source.path, { mipmaps = true }), used = cache.frame }
      cache.files[source.path] = entry
    end
  else
    local sizes = cache.documents[source.data]
    if not sizes then
      sizes = {}
      cache.documents[source.data] = sizes
    end
    entry = sizes[class]
    if not entry then
      entry = { texture = rasterize(source.data, class), used = cache.frame }
      sizes[class] = entry
    end
  end
  local held = assert(entry)
  held.used = cache.frame
  return held.texture
end

-- Releases the textures that were last drawn before the frame.
local function drop<K>(entries: { [K]: Entry }, before: number): ()
  for key, entry in entries do
    if entry.used < before then
      entry.texture:release()
      entries[key] = nil
    end
  end
end

local function dropAll(cache: Cache, before: number): ()
  drop(cache.files, before)
  for data, sizes in cache.documents do
    drop(sizes, before)
    if next(sizes) == nil then
      cache.documents[data] = nil
    end
  end
end

-- Advances the frame and releases textures that have not been drawn recently.
function images.collect(cache: Cache): ()
  cache.frame += 1
  dropAll(cache, cache.frame - IDLE_FRAMES)
end

function images.release(cache: Cache): ()
  dropAll(cache, math.huge)
end

return images
