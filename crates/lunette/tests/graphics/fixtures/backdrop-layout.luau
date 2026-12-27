-- Renders the backdrop control panel's two views alone, each seen squarely, to check where their shaders place the
-- columns, the caps, and the marks, and in which colours. Unless a case blends, a pixel holds one shape's own colour
-- and alpha.

local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local kinds = require '@lunette-plugins/environment/backdrop/private/visualisation/kinds'
local scene = require '@lunette-plugins/environment/backdrop/private/visualisation/scene'
local pixels = require './support/pixels'
local render = require './support/render'
local expect = testing.expect
local test = testing.suite()

local PALETTE: scene.Palette = { bass = { 0.8, 0.1, 0.1 }, mid = { 0.1, 0.8, 0.1 }, treble = { 0.1, 0.1, 0.8 } }
local ACCENT = { 1, 1, 0, 1 }
-- The light on a face toward the viewer, on one toward the right, and on one toward the top of the tipped model.
local LENGTH = math.sqrt(0.4 ^ 2 + 0.7 ^ 2 + 0.6 ^ 2)
local FRONT = 0.55 + 0.45 * 0.6 / LENGTH
local RIGHT = 0.55
local TOP = 0.55 + 0.45 * (0.7 + 0.6) * math.sqrt(0.5) / LENGTH

type View = { width: number, height: number, depth: number, opacity: number?, scrim: number? }
type Look = {
  read size: { read [number]: number },
  read pose: Mat4,
  read width: number,
  read height: number,
  read blend: boolean?,
}

-- The levels and balances of one row, silent past their ends.
local function row(history: scene.History, spectrum: { number }, stereo: { number }?): ()
  scene.push(history, { spectrum = spectrum, stereo = stereo or {}, waves = {} } :: any)
end

-- Draws a view's volume to an image that spans the look's width and height about the pose's -z axis.
local function draw(
  name: string,
  given: { history: scene.History?, observed: scene.Observed? },
  view: View,
  look: Look
): pixels.ImageData
  local releases: { () -> () } = {}
  local visuals: { [string]: uiHost.Visual } = {}
  local owner = {
    effect = function(_: unknown, acquire: () -> () -> ()): ()
      table.insert(releases, acquire())
    end,
  }
  local host = {
    registerKind = function(...: unknown): () end,
    registerVisual = function(_: unknown, _: unknown, visual: string, run: uiHost.Visual): ()
      visuals[visual] = run
    end,
  }
  kinds.register(host :: any, owner :: any, {
    history = given.history or scene.newHistory(),
    observed = given.observed or { frame = { waves = {} } :: any, raw = {} },
    palette = PALETTE,
    miniature = function(...: unknown): () end,
    sectors = 12,
    hold = 0.65,
  })
  local volumeDraw: ((Pass, uiHost.Volume) -> ())? = nil
  visuals['desktop/backdrop/' .. name](
    {
      theme = { colors = { sunken = {}, accent = ACCENT }, radii = {} },
      props = { size = view.depth },
    } :: any,
    {
      box = function(...: unknown): () end,
      volume = function(_: unknown, _: unknown, spec: uiHost.VolumeSpec): ()
        volumeDraw = spec.draw
      end,
    } :: any
  )
  local width, height = look.size[1], look.size[2]
  local texture = render.target(width, height)
  local depth = lovr.graphics.newTexture(width, height, { format = 'd32f', usage = 'render', samples = 1 })
  local pass = lovr.graphics.newPass { texture = texture, depth = depth, samples = 1 }
  pass:setClear(0, 0, 0, 0)
  if not look.blend then
    pass:setBlendMode(nil)
  end
  pass:setViewPose(1, look.pose)
  -- The far plane comes first, because the nearest depth is one.
  local x, y = look.width / 2, look.height / 2
  pass:setProjection(1, lovr.math.mat4():orthographic(-x, x, y, -y, 4, 0))
  assert(volumeDraw)(
    pass,
    {
      width = view.width,
      height = view.height,
      depth = view.depth,
      opacity = view.opacity or 1,
      scrim = view.scrim or 0,
      pose = lovr.math.newMat4(),
    } :: any
  )
  local image = pixels.read(render.read(texture, pass))
  for index = #releases, 1, -1 do
    releases[index]()
  end
  return image
end

local EXACT = 2.5 / 255
-- A mark is round, so its shade changes across the few pixels it covers.
local ROUND = 0.1

local function near(
  sample: pixels.Sample,
  color: { read [number]: number },
  alpha: number,
  what: string,
  tolerance: number?
): ()
  expect.near(sample.r, color[1], tolerance or EXACT, what .. ' red')
  expect.near(sample.g, color[2], tolerance or EXACT, what .. ' green')
  expect.near(sample.b, color[3], tolerance or EXACT, what .. ' blue')
  expect.near(sample.a, alpha, EXACT, what .. ' alpha')
end

local function scaled(color: { read [number]: number }, by: number): { number }
  return { color[1] * by, color[2] * by, color[3] * by }
end

-- A volume whose skyline is one metre square, so a band is an eighth of the image.
local FLAT: View = { width = 1 / 0.94, height = 1 / 0.9, depth = 0.24 }
local SIDE = 256
local SLOT = SIDE / 8
-- The pixels from a band's middle to the middle of each of its columns.
local OFFSET = SLOT * 0.75 / 4

local function front(history: scene.History, raw: { number }?, view: View?): pixels.ImageData
  return draw(
    'skyline',
    { history = history, observed = { frame = { waves = {} } :: any, raw = raw or {} } },
    view or FLAT,
    {
      size = { SIDE, SIDE },
      pose = lovr.math.newMat4():translate(0, 0, 2),
      width = 1,
      height = 1,
    }
  )
end

-- Pixels drawn in a column of the image, and the lowest of them.
local function drawn(image: pixels.ImageData, x: number): (number, number)
  local count, lowest = 0, -1
  for y = 0, image.height - 1 do
    if pixels.at(image, math.floor(x), y).a > 0 then
      count, lowest = count + 1, y
    end
  end
  return count, lowest
end

test('a band stands two columns on the floor, left then right, in its own colour and brighter when louder', function()
  local history = scene.newHistory()
  row(history, { 0.5, 0.5, 0, 1, 0, 0, 0.5 }, { 0, 0.25, 0, 0, 0, 0, -0.5 })
  local image = front(history)
  local levels = { { 0.5, 0.5 }, { 0.25, 0.5 }, { 0, 0 }, { 1, 1 }, { 0, 0 }, { 0, 0 }, { 0.5, 0 }, { 0, 0 } }
  for band, pair in levels do
    local middle = (band - 0.5) * SLOT
    local color = if band <= 3 then PALETTE.bass elseif band <= 6 then PALETTE.mid else PALETTE.treble
    for side, level in pair do
      local x = middle + (side * 2 - 3) * OFFSET
      local tall, lowest = drawn(image, x)
      local what = `band {band} side {side}`
      expect.near(tall, SIDE * math.max(level, 0.01), 1, what .. ' height')
      expect.equal(lowest, SIDE - 1, what .. ' stands on the floor')
      near(pixels.at(image, math.floor(x), SIDE - 1), scaled(color, (0.35 + 0.65 * level) * FRONT), 1, what)
    end
    expect.equal((drawn(image, middle - SLOT / 2 + 1)), 0, `a gap before band {band}`)
  end
end)

test('a cap marks the analysed level of each sounding band', function()
  local image = front(scene.newHistory(), { 0, 0.25, 0, 0, 0, 0.75 })
  for band = 1, 8 do
    local x = (band - 0.5) * SLOT
    local count, lowest = drawn(image, x)
    local level = if band == 2 then 0.25 elseif band == 6 then 0.75 else 0
    if level > 0 then
      expect.near(count, SIDE * 0.012, 1, `the cap of band {band} is thin`)
      expect.near(lowest, SIDE * (1 - level), 1, `the cap of band {band} rests on its level`)
      near(pixels.at(image, math.floor(x), lowest), { FRONT, FRONT, FRONT }, 1, `the cap of band {band}`)
      expect.truthy(pixels.at(image, math.floor(x + SLOT * 0.35), lowest).a > 0, 'the cap spans both columns')
    else
      expect.equal(count, 0, `band {band} is silent`)
    end
  end
end)

test('older rows recede toward the panel and fade, inside the depth', function()
  local history = scene.newHistory()
  for index = 1, scene.ROWS do
    local spectrum = table.create(8, 0)
    spectrum[8] = index / scene.ROWS
    row(history, spectrum)
  end
  -- From the right, so the image runs from the front of the volume to the panel.
  local step = 8
  local image = draw('skyline', { history = history }, FLAT, {
    size = { scene.ROWS * step, 120 },
    pose = lovr.math.newMat4():translate(2, 0, FLAT.depth / 2):rotate(math.pi / 2, 0, 1, 0),
    width = FLAT.depth,
    height = 1,
  })
  for age = 1, scene.ROWS do
    local level = (scene.ROWS + 1 - age) / scene.ROWS
    local x = (age - 0.5) * step
    expect.near(drawn(image, x), 120 * level, 1, `row {age} has its own height`)
    local color = scaled(PALETTE.treble, (0.35 + 0.65 * level) * RIGHT)
    near(pixels.at(image, math.floor(x), 119), color, 1 - 0.85 * (age - 1) / scene.ROWS, `row {age}`)
    expect.equal((drawn(image, (age - 1) * step)), 0, `a gap before row {age}`)
  end
end)

test('a newer row draws over an older one, and a cap over the columns', function()
  local history = scene.newHistory()
  row(history, table.create(8, 1))
  row(history, table.create(8, 0.5))
  local image = front(history, table.create(8, 0.25))
  local x = math.floor(SLOT / 2 + OFFSET)
  expect.near(pixels.at(image, x, SIDE - 1).a, 1, 1 / 255, 'the newer row hides the older')
  expect.near(pixels.at(image, x, 8).a, 1 - 0.85 / scene.ROWS, 1.5 / 255, 'the older row shows above it')
  near(pixels.at(image, x, math.floor(SIDE * 0.75) - 1), { FRONT, FRONT, FRONT }, 1, 'the cap')
end)

test('a translucent column shows its own back and the older rows through it', function()
  local history = scene.newHistory()
  row(history, table.create(8, 1))
  row(history, table.create(8, 1))
  local view = table.clone(FLAT)
  view.opacity = 0.5
  local image = draw('skyline', { history = history }, view, {
    size = { SIDE, SIDE },
    pose = lovr.math.newMat4():translate(0, 0, 2),
    width = 1,
    height = 1,
    blend = true,
  })
  -- Each column covers a pixel with its back and then its front.
  local newer, older = 0.5, 0.5 * (1 - 0.85 / scene.ROWS)
  local expected = 1 - (1 - newer) ^ 2 * (1 - older) ^ 2
  expect.near(pixels.at(image, math.floor(SLOT / 2 + OFFSET), SIDE / 2).a, expected, 0.02, 'four faces blend')
end)

-- The view from above a unit model's tipped ground at a point on it, with +x to the right and -z up.
local MODEL: View = { width = 2.8, height = 2.8, depth = 2.8 }
local function overhead(x: number, z: number): Mat4
  local pose = lovr.math.newMat4():translate(0, 0, MODEL.depth / 2):rotate(math.pi / 4, 1, 0, 0)
  return pose:translate(x, 0, z):rotate(-math.pi / 2, 1, 0, 0):translate(0, 0, 2)
end

test('a scrim darkens the encoded colour, and opacity scales alpha, in both views', function()
  local history = scene.newHistory()
  row(history, table.create(8, 1))
  local view = table.clone(FLAT)
  view.scrim, view.opacity = 0.4, 0.5
  local expected = {}
  for channel = 1, 3 do
    expected[channel] = lovr.math.gammaToLinear(lovr.math.linearToGamma(PALETTE.bass[channel]) * 0.6) * FRONT
  end
  near(pixels.at(front(history, nil, view), math.floor(SLOT / 2 + OFFSET), SIDE / 2), expected, 0.5, 'the column')
  local white = lovr.math.gammaToLinear(0.6) * TOP
  local model = table.clone(MODEL)
  model.scrim, model.opacity = 0.4, 0.5
  local image = draw('model', {}, model, {
    size = { 16, 16 },
    pose = overhead(0, 0),
    width = 0.1,
    height = 0.1,
  })
  near(pixels.at(image, 8, 8), { white, white, white }, 0.5, 'the head')
end)

test('the model lays each mark on its ground at its own place, size, and colour', function()
  local observed: scene.Observed = {
    raw = {},
    facing = 0.5,
    anchor = 0.25,
    frame = {
      waves = {
        { age = 0, strength = 1, position = 0, band = 'bass', lifetime = 1, frequency = 0.5 },
        { age = 0.5, strength = 1, position = 0.75, band = 'treble', lifetime = 1, frequency = 0.5 },
      },
    } :: any,
  }
  local size, span = 300, 2.4
  local image = draw('model', { observed = observed }, MODEL, {
    size = { size, size },
    pose = overhead(0, 0),
    width = span,
    height = span,
  })
  local function at(turn: number, distance: number): pixels.Sample
    local angle = turn * 2 * math.pi
    local x, z = math.sin(angle) * distance, math.cos(angle) * distance
    return pixels.at(image, math.floor((x / span + 0.5) * size), math.floor((z / span + 0.5) * size))
  end
  local white, accent = { TOP, TOP, TOP }, { TOP, TOP, 0 }
  near(at(0, 0), white, 1, 'the head', ROUND)
  near(at(0.5, 0.4), white, 1, 'the facing', ROUND)
  expect.truthy(at(0.5, 0.7).b < 0.5, 'the facing ends inside the rim')
  near(at(0.25, 0.8), accent, 1, 'the anchor', ROUND)
  for side = -1, 1, 2 do
    near(at(0.25 + side * 0.65 / 12, 0.6), accent, 0.5, 'a bound of the hold', ROUND)
    expect.truthy(at(0.25 + side * 0.65 / 12, 0.25).r < 0.5, 'a bound starts away from the head')
  end
  for sector = 0, 11 do
    near(at((sector + 0.5) / 12, 1.02), white, 1, `the tick of sector {sector}`, ROUND)
  end
  local ground = { lovr.math.gammaToLinear(0.16, 0.18, 0.22) }
  near(at(0.375, 0.5), scaled(ground, TOP), 0.9, 'the ground')
  expect.equal(at(0.375, 1.1).a, 0, 'the ground ends past the rim')
  near(at(0, 0.5), scaled(PALETTE.bass, TOP), 1, 'the bass onset', ROUND)
  near(at(0.75, 0.9), scaled(PALETTE.treble, TOP), 0.5, 'the older treble onset', ROUND)
  expect.truthy(at(0.75, 0.9 - 0.1).b > 0.4, 'the older onset has grown')
  expect.truthy(at(0, 0.5 + 0.1).r < 0.5, 'the new onset has not')
end)

test('a rod is lit around its own axis', function()
  local observed: scene.Observed = { raw = {}, anchor = 0.25, frame = { waves = {} } :: any }
  local size, span, radius = 200, 0.08, 0.03
  local image = draw('model', { observed = observed }, MODEL, {
    size = { size, size },
    pose = overhead(0.8, 0),
    width = span,
    height = span,
  })
  local light = vector.normalize(vector.create(-0.4, 0.7, 0.6))
  -- The anchor lies along +x here, so its surface turns toward +z and -z.
  for _, across in { -0.8, -0.4, 0, 0.4, 0.8 } do
    local x, y, z = lovr.math.newMat4():rotate(math.pi / 4, 1, 0, 0):mul(0, math.sqrt(1 - across ^ 2), across)
    local shade = 0.55 + 0.45 * math.max(vector.dot(vector.create(x, y, z), light), 0)
    local sample = pixels.at(image, size / 2, math.floor((across * radius / span + 0.5) * size))
    near(sample, { shade, shade, 0 }, 1, `the rod {across} of its radius across`, 0.02)
  end
end)

return test
