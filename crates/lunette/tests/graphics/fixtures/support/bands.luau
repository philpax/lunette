-- Production captures of the backdrop sky shared by the band fixtures, and the band whose palette hue an added
-- light matches.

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

return bands
