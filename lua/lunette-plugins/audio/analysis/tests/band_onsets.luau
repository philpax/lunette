local testing = require '@testing'
local expect = testing.expect
local features = require '../private/features'
local signals = require './support/band-signals'
local test = testing.suite()

local hops, noise = signals.hops, signals.noise

type Hop = features.Hop

local function peaks(list: { Hop }): (number, number, number)
  local bass, mid, treble = 0, 0, 0
  for _, hop in list do
    bass, mid, treble = math.max(bass, hop.bassOnset), math.max(mid, hop.midOnset), math.max(treble, hop.trebleOnset)
  end
  return bass, mid, treble
end

test('band onsets separate kicks from hi-hats and ignore steady noise', function()
  local random = noise(7)
  local kick = hops(2048, 36000, function(frame: number): number
    local t = (frame % 24000) / 48000
    return math.sin(2 * math.pi * 55 * t) * math.exp(-t * 12) * 0.6 + random() * 0.01
  end)
  local bass, _, treble = peaks(kick)
  expect.equal(bass, 1, 'a kick saturates the bass onset')
  expect.equal(treble, 0, 'a kick leaves the treble onset silent')

  local previous = 0
  local hat = hops(2048, 24000, function(frame: number): number
    local t = (frame % 6000) / 48000
    local value = random()
    local high = value - previous
    previous = value
    return math.sin(2 * math.pi * 220 * frame / 48000) * 0.3 + high * math.exp(-t * 80) * 0.3
  end)
  bass, _, treble = peaks(hat)
  expect.equal(treble, 1, 'a hi-hat saturates the treble onset')
  expect.equal(bass, 0, 'a hi-hat leaves the bass onset silent')

  for _, scale in { 0.3, 0.003 } do
    local steady = hops(2048, 24000, function(): number
      return random() * scale
    end)
    local quiet, middle, high = peaks(steady)
    expect.truthy(quiet < 0.25 and middle < 0.25 and high < 0.25, 'steady noise stays below a quarter onset')
  end
end)

test('band onsets are zero on the first window and below the silence floor', function()
  local first = hops(2048, 4800, function(frame: number): number
    return if frame % 4000 < 40 then 0.9 else 0
  end)
  expect.equal(first[1].bassOnset + first[1].midOnset + first[1].trebleOnset, 0, 'first window is a baseline')
  local silent = hops(2048, 9600, function(frame: number): number
    return if frame % 2000 < 4 then 0.0005 else 0
  end)
  for _, hop in silent do
    expect.equal(hop.bassOnset + hop.midOnset + hop.trebleOnset, 0, 'below RMS 0.001 there is no onset')
  end
end)

test('band onset mapping is monotonic and bounded', function()
  local last = 0
  for step = 0, 100 do
    local value = features.bandOnset(step / 100)
    expect.truthy(value >= last and value >= 0 and value <= 1, 'monotonic and bounded')
    last = value
  end
  expect.equal(features.bandOnset(0.3), 0, 'floor')
  expect.equal(features.bandOnset(0.71), 1, 'saturation')
end)

return test
