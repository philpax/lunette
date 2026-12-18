-- Production captures of the backdrop sky shared by the band fixtures, and the band whose palette hue an added
-- light matches.

local testing = require '@testing'
local aurora = require './aurora'
local pixels = require './pixels'
local model = require '@lunette-plugins/environment/backdrop/private/rendering/model'
local config = require '@lunette-plugins/environment/backdrop/config'

local bands = {}

bands.ZERO = { bass = 0, mid = 0, treble = 0, spectrum = { 0, 0, 0, 0, 0, 0, 0, 0 } } :: model.Features

function bands.snapshot(
  features: model.Features,
  onset: model.Onset?,
  age: number?,
  quality: ('low' | 'standard' | 'high')?
): pixels.ImageData
  local image: pixels.ImageData? = nil
  aurora.withFixture(
    { motion = 0, response = 1, fadeDuration = 5, quality = quality },
    function(current: aurora.Fixture): ()
      current.state:setFeatures(features)
      aurora.settle(current)
      current.state:setFeatures(features, if onset then { onset } else nil)
      aurora.update(current, age or 0.15)
      image = pixels.read(aurora.capture(current))
    end
  )
  assert(image, 'production snapshot was not captured')
  return image
end

bands.PALETTE = config.schema.parse({}).palette

-- The band whose configured colour points most nearly the same way as the added light, by cosine similarity.
-- Palette hues are not primaries, so the dominant channel would misclassify violet treble light as red.
function bands.nearest(added: pixels.Added): model.Band
  local best: model.Band, score = 'bass', -math.huge
  local length = math.sqrt(added.r ^ 2 + added.g ^ 2 + added.b ^ 2)
  for _, band in { 'bass', 'mid', 'treble' } :: { model.Band } do
    local colour = bands.PALETTE[band]
    local dot = added.r * colour[1] + added.g * colour[2] + added.b * colour[3]
    local similarity = dot / math.max(length * math.sqrt(colour[1] ^ 2 + colour[2] ^ 2 + colour[3] ^ 2), 1e-12)
    if similarity > score then
      best, score = band, similarity
    end
  end
  return best
end

-- Checks that an onset in `band` adds light in the band's own palette hue. Treble glints each twinkle briefly at
-- their own moment, so the light is summed across the onset's life.
function bands.expectOnsetHue(band: model.Band): ()
  local added: pixels.Added = { r = 0, g = 0, b = 0, y = 0 }
  for step = 1, 8 do
    local onset: model.Onset = { strength = 1, position = 0.5, band = band }
    -- Visibility is still fading in, so each age compares against a baseline of the same age.
    local age = model.waveLifetimes[band] * step / 9
    local sample = pixels.added(bands.snapshot(bands.ZERO, nil, age), bands.snapshot(bands.ZERO, onset, age))
    added.r += sample.r
    added.g += sample.g
    added.b += sample.b
  end
  print('aurora onset hue', band, added.r, added.g, added.b)
  -- Treble glints cover under a pixel each at this resolution, so the bar only excludes no light at all.
  testing.expect.truthy(added.r + added.g + added.b > 1e-6, band .. ' onset adds visible light')
  testing.expect.equal(bands.nearest(added), band, band .. ' onset hue')
end

return bands
