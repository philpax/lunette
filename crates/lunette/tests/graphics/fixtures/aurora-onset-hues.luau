-- Each audio band's onset adds light in its own palette hue.

local testing = require '@testing'
local bands = require './support/bands'
local pixels = require './support/pixels'
local model = require '@lunette-plugins/environment/backdrop/private/rendering/model'
local test = testing.suite()

test('band onsets add light in their own palette hue', function(): ()
  for _, band in { 'bass', 'mid', 'treble' } :: { model.Band } do
    -- Treble glints each twinkle briefly at their own moment, so every band sums its light across its life.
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
end)

return test
