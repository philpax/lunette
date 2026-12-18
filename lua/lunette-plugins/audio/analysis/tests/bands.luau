local testing = require '@testing'
local expect = testing.expect
local features = require '../private/features'
local signals = require './support/band-signals'
local test = testing.suite()

local hops, noise = signals.hops, signals.noise

test('the eight spectrum bands partition the three coarse bands at every size', function()
  for _, size in { 512, 1024, 2048 } do
    for seed = 1, 3 do
      local random = noise(seed)
      local phase = seed * 0.37
      for _, hop in
        hops(size, 4800, function(frame: number): number
          return random() * 0.2 + math.sin(phase + frame * seed * 0.011) * 0.3
        end)
      do
        local spectrum = hop.spectrum
        expect.equal(#spectrum, features.SPECTRUM_BANDS, 'eight bands')
        local bass, mid, treble =
          spectrum[1] + spectrum[2] + spectrum[3], spectrum[4] + spectrum[5] + spectrum[6], spectrum[7] + spectrum[8]
        expect.near(bass, hop.bassPower, 1e-12 + hop.bassPower * 1e-9, 'bass bands sum to bass power')
        expect.near(mid, hop.midPower, 1e-12 + hop.midPower * 1e-9, 'mid bands sum to mid power')
        expect.near(treble, hop.treblePower, 1e-12 + hop.treblePower * 1e-9, 'treble bands sum to treble power')
      end
    end
  end
end)

test('a tone lights the spectrum band that contains it', function()
  for band, frequency in { 45, 90, 180, 350, 700, 1400, 2800, 6000 } do
    local list = hops(2048, 4800, function(frame: number): number
      return math.sin(2 * math.pi * frequency * frame / 48000) * 0.5
    end)
    local spectrum = list[#list].spectrum
    local loudest = 1
    for index, power in spectrum do
      if power > spectrum[loudest] then
        loudest = index
      end
    end
    expect.equal(loudest, band, frequency .. ' Hz band')
  end
end)

return test
