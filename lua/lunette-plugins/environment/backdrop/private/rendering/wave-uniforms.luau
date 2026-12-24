-- Prepares onset travel and decay once per frame instead of in each shader invocation.
local model = require './model'

local uniforms = {}
local BAND_INDEX = table.freeze { bass = 1, mid = 2, treble = 3 } :: { read [model.Band]: number }

-- What the shaders read about the waves. A renderer keeps one and fills it in for every frame.
export type Waves = {
  read waves: { { number } },
  read details: { { number } },
  -- The slots after the last wave of each band.
  read ends: { number },
  live: number,
}

function uniforms.new(): Waves
  local waves = table.create(model.MAX_WAVES) :: { { number } }
  local details = table.create(model.MAX_WAVES) :: { { number } }
  for index = 1, model.MAX_WAVES do
    waves[index], details[index] = { 0, 0, 0, 0 }, { 0, 0, 0, 0 }
  end
  return { waves = waves, details = details, ends = { 0, 0, 0, 0 }, live = 0 }
end

-- The model supplies a contiguous array of waves with a closed Band union. Stable grouping preserves each
-- shader accumulator's term order without changing the model's chronological wave order.
function uniforms.fill(into: Waves, source: { model.Wave }, responseStrength: number): ()
  local live = math.min(#source, model.MAX_WAVES)
  local bass, mid = 0, 0
  for index = 1, live do
    local band = source[index].band
    bass += if band == 'bass' then 1 else 0
    mid += if band == 'mid' then 1 else 0
  end
  local ends = into.ends
  ends[1], ends[2], ends[3] = bass, bass + mid, live
  local nextBass, nextMid, nextTreble = 0, bass, bass + mid
  for index = 1, live do
    local wave = source[index]
    local band = wave.band
    local slot: number
    if band == 'bass' then
      nextBass += 1
      slot = nextBass
    elseif band == 'mid' then
      nextMid += 1
      slot = nextMid
    else
      nextTreble += 1
      slot = nextTreble
    end
    local entry = into.waves[slot]
    entry[1] = wave.age
    entry[2] = wave.strength * (1 - wave.age / wave.lifetime) * responseStrength
    entry[3], entry[4] = wave.position, BAND_INDEX[band]
    uniforms.detail(into.details[slot], wave)
  end
  -- The slots past the last wave of an earlier frame are cleared already.
  for index = live + 1, into.live do
    local entry, detail = into.waves[index], into.details[index]
    for lane = 1, 4 do
      entry[lane], detail[lane] = 0, 0
    end
  end
  into.live = live
end

function uniforms.detail(into: { number }, wave: model.Wave): ()
  local detail = math.clamp(wave.frequency, 0, 1)
  local speed = if wave.band == 'bass' then 0.3 else 0.16
  local decay = if wave.band == 'bass' then 1.2 else if wave.band == 'mid' then 1.5 else 3
  local rise = math.clamp(wave.age / 0.08, 0, 1)
  into[1] = detail
  into[2] = wave.age * speed * (0.9 + 0.2 * detail)
  into[3] = math.exp(-wave.age * decay) * (if wave.band == 'treble' then rise * rise * (3 - 2 * rise) else 1)
  into[4] = math.exp(-wave.age * 8)
end

return uniforms
