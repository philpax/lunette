local testing = require '@testing'
local model = require '../private/rendering/model'
local uniforms = require '../private/rendering/wave-uniforms'
local test = testing.suite()

local function wave(band: model.Band, age: number, frequency: number): model.Wave
  return { age = age, frequency = frequency, band = band, strength = 1, position = 0.5, lifetime = 1.2 }
end

local function detail(value: model.Wave): { number }
  local result = { 0, 0, 0, 0 }
  uniforms.detail(result, value)
  return result
end

test('onset preparation preserves travel and decay bounds across each lifetime', function()
  for _, band: model.Band in { 'bass', 'mid', 'treble' } do
    local previousTravel, previousDecay, previousFlash = 0, 1, 1
    for step = 0, 120 do
      local age = step * model.waveLifetimes[band] / 120
      local value = detail(wave(band, age, 0.5))
      testing.expect.equal(value[1], 0.5, 'frequency remains independent of age')
      testing.expect.truthy(value[2] >= previousTravel, 'the wavefront never travels backward')
      testing.expect.truthy(value[3] >= 0 and value[3] <= 1, 'band decay stays bounded')
      testing.expect.truthy(value[4] <= previousFlash and value[4] > 0, 'the initial flash decays')
      if band ~= 'treble' or age >= 0.09 then
        testing.expect.truthy(value[3] <= previousDecay, 'the settled onset decays')
      end
      previousTravel, previousDecay, previousFlash = value[2], value[3], value[4]
    end
  end
end)

test('new treble onsets rise from zero and frequency bounds control travel', function()
  testing.expect.equal(detail(wave('treble', 0, 0.5))[3], 0, 'treble starts dark')
  for _, band: model.Band in { 'bass', 'mid', 'treble' } do
    local low, high = detail(wave(band, 0.2, 0)), detail(wave(band, 0.2, 1))
    testing.expect.truthy(low[2] < high[2], 'higher detail travels faster')
    testing.expect.equal(low[3], high[3], 'frequency does not change decay')
    testing.expect.equal(low[4], high[4], 'frequency does not change the initial flash')
    local below, above = detail(wave(band, 0.2, -1)), detail(wave(band, 0.2, 2))
    for lane = 1, 4 do
      testing.expect.equal(below[lane], low[lane], 'lower detail is clamped')
      testing.expect.equal(above[lane], high[lane], 'upper detail is clamped')
    end
  end
end)

test('packing preserves empty, mixed-band, and full inputs without mutating them', function()
  local order = { 'treble', 'bass', 'mid', 'bass' }
  -- One set of uniforms serves every frame, so fewer waves follow more.
  local filled = uniforms.new()
  for _, count in { 0, 1, 4, model.MAX_WAVES, 4, 1, 0 } do
    local source = {}
    for index = 1, count do
      local value = wave(order[(index - 1) % #order + 1], 0.2, 0.5)
      value.position = index / (model.MAX_WAVES + 1)
      source[index] = table.freeze(value)
    end
    table.freeze(source)
    uniforms.fill(filled, source, 0.7)
    local packed, details, ends = filled.waves, filled.details, filled.ends
    testing.expect.equal(filled.live, count, 'all live waves are retained')
    local slot = 0
    for band, name in { 'bass', 'mid', 'treble' } do
      for _, value in source do
        if value.band == name then
          slot += 1
          testing.expect.equal(packed[slot][3], value.position, 'source order is stable within each band')
          testing.expect.equal(packed[slot][4], band, 'each wave keeps its band')
        end
      end
      testing.expect.equal(ends[band], slot, 'band ends match their packed ranges')
    end
    for index = count + 1, model.MAX_WAVES do
      for lane = 1, 4 do
        testing.expect.equal(packed[index][lane], 0, 'inactive wave slots are cleared')
        testing.expect.equal(details[index][lane], 0, 'inactive detail slots are cleared')
      end
    end
  end
end)

return test
