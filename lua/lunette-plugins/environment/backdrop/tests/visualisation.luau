local testing = require '@testing'
local config = require '../config'
local marks = require './support/marks'
local model = require '../private/rendering/model'
local scene = require '../private/visualisation/scene'
local expect = testing.expect
local test = testing.suite()

local palette = config.schema.parse({}).palette

local function frame(waves: { model.Wave }?): model.Frame
  local state = model.new(config.schema.parse {})
  local current = state:update(0, true)
  return table.freeze {
    visibility = current.visibility,
    time = current.time,
    bass = 0,
    mid = 0,
    treble = 0,
    brightness = 1,
    spectrum = current.spectrum,
    stereo = current.stereo,
    responseStrength = 1,
    onsetGap = nil,
    discardedHops = 0,
    waves = waves or {},
  } :: any
end

-- A frame whose bands hold these levels and balances, silent past their ends.
local function sounding(spectrum: { number }, stereo: { number }): model.Frame
  return { spectrum = spectrum, stereo = stereo, waves = {} } :: any
end

local function observe(waves: { model.Wave }?, facing: number?, anchor: number?): scene.Observed
  return { frame = frame(waves), raw = table.create(8, 0), facing = facing, anchor = anchor }
end

test('a centred band has two equal columns at its level, and a balanced one leans to its louder side', function()
  local history = scene.newHistory()
  scene.push(history, sounding({ 0.5, 0.5, 0.5 }, { 0, 0.25, -0.5 }))
  local levels = history.levels
  expect.near(levels[1], 0.5, 1e-9, 'the left column at the level')
  expect.near(levels[2], 0.5, 1e-9, 'the right column the same')
  expect.near(levels[3], 0.25, 1e-9, 'the quieter left side is lower by the balance')
  expect.near(levels[4], 0.5, 1e-9, 'the louder right side keeps the level')
  expect.near(levels[5], 0.5, 1e-9)
  expect.near(levels[6], 0, 1e-9, 'a wholly left band has nothing on the right')
  expect.equal(levels[7], 0, 'a silent band is empty')
end)

test('the history puts the newest row first and forgets the oldest', function()
  local history = scene.newHistory()
  for index = 1, scene.ROWS + 5 do
    scene.push(history, sounding(table.create(8, index / 100), table.create(8, 0)))
    expect.equal(history.rows, math.min(index, scene.ROWS), 'the rows sampled')
    expect.equal(#history.levels, scene.ROWS * scene.COLUMNS, 'the storage keeps its size')
  end
  for age = 1, scene.ROWS do
    for column = 1, scene.COLUMNS do
      local level = history.levels[(age - 1) * scene.COLUMNS + column]
      expect.near(level, (scene.ROWS + 6 - age) / 100, 1e-9, `row {age} column {column}`)
    end
  end
end)

test('levels that are missing, not finite, or out of range stay within the volume', function()
  local wild = { 0 / 0, math.huge, -math.huge, -1, 2, 0.5, 0.5 }
  local history = scene.newHistory()
  scene.push(history, sounding(wild, { 1, 0 / 0, 1, 1, 9, 0 / 0, -9 }))
  local caps = scene.caps(wild, {})
  for column = 1, scene.COLUMNS do
    local level = history.levels[column]
    expect.truthy(level >= 0 and level <= 1, `column {column} is {level}`)
  end
  for band, expected in { 0, 1, 0, 0, 1, 0.5, 0.5, 0 } do
    expect.equal(caps[band], expected, `the cap of band {band}`)
  end
end)

test('the model marks the facing, the anchor and its hold, each sector edge, and live onsets on their rings', function()
  local markers = scene.newMarkers(12)
  local observed = observe({
    { age = 0, strength = 1, position = 0.25, band = 'bass', lifetime = 0.9, frequency = 0.5 },
    { age = 0.6, strength = 1, position = 0.5, band = 'treble', lifetime = 0.9, frequency = 0.5 },
  }, 0.5, 0.5)
  scene.mark(markers, observed, palette, 0.65, { 0, 0, 1, 1 })
  expect.equal(markers.count, 12 + 3 + 1 + 3, 'the ticks, the anchor with its bounds, the facing, the head, two onsets')
  local shown = marks.read(markers.data, markers.count)
  local anchor, bound, needle, head, bass, treble = shown[13], shown[14], shown[16], shown[17], shown[18], shown[19]
  expect.near(vector.magnitude(shown[1].from), 0.94, 1e-6, 'a tick starts inside the rim')
  expect.near(vector.magnitude(shown[1].to), 1.08, 1e-6, 'and ends past it')
  expect.near(anchor.to.z, -1.08, 1e-6, 'the anchor reaches past the rim')
  expect.equal(anchor.color[3], 1, 'in the accent')
  local angle = math.atan2(bound.to.x, bound.to.z) / (2 * math.pi) % 1
  expect.near(angle, 0.5 - 0.65 / 12, 1e-6, 'the hold reaches 0.65 of a sector either side')
  expect.equal(bound.color[4], 0.5, 'the bounds are fainter than the anchor')
  expect.near(needle.to.z, -0.6, 1e-6, 'facing 0.5 points to -z')
  expect.near(needle.to.x, 0, 1e-6)
  expect.equal(head.from, head.to, 'the head is a ball')
  expect.near(bass.from.x, 0.5, 1e-6, 'a quarter turn lies along +x, on the bass ring')
  expect.near(vector.magnitude(treble.from), 0.9, 1e-6, 'treble sits on the outer ring')
  expect.truthy(treble.radius > bass.radius, 'an older onset has grown')
  expect.truthy(treble.color[4] < bass.color[4], 'and faded')
end)

test('marks that end leave none behind, and full pools fit the capacity', function()
  local markers = scene.newMarkers(12)
  local waves: { model.Wave } = {}
  for band, size in model.wavePools do
    for _ = 1, size do
      table.insert(waves, { age = 0, strength = 1, position = 0, band = band, lifetime = 1, frequency = 0.5 })
    end
  end
  scene.mark(markers, observe(waves, 0.5, 0.5), palette, 0.65, { 1, 1, 1 })
  expect.equal(markers.count, scene.capacity(12), 'every mark at once')
  scene.mark(markers, observe(), palette, 0.65, { 1, 1, 1 })
  expect.equal(markers.count, 12 + 1, 'only the ticks and the head remain')
  local fresh = scene.newMarkers(12)
  scene.mark(fresh, observe(), palette, 0.65, { 1, 1, 1 })
  for index = 1, fresh.count * scene.MARK_NUMBERS do
    expect.equal(markers.data[index], fresh.data[index], `number {index} matches fresh marks`)
  end
end)

test('the summary counts each pool, the skipped onsets, and silence', function()
  local observed: scene.Observed = {
    frame = frame {
      { age = 0, strength = 1, position = 0.25, band = 'mid', lifetime = 1.2, frequency = 0.5 },
    },
    raw = table.create(8, 0),
  }
  local summary = scene.summary(observed)
  expect.equal(summary.pools[2].used, 1)
  expect.equal(summary.pools[2].size, model.wavePools.mid)
  expect.equal(summary.silent, false, 'a live onset is sound')
  expect.equal(
    scene.caption(summary),
    `Onsets: bass 0/{model.wavePools.bass}, mid 1/{model.wavePools.mid}, treble 0/{model.wavePools.treble}`
  )
  local quiet = scene.summary { frame = frame(), raw = table.create(8, 0) }
  expect.equal(quiet.silent, true)
  expect.equal(scene.caption(quiet), 'Silent.')
  expect.equal(scene.sameSummary(summary, quiet), false)
  expect.equal(scene.sameSummary(summary, scene.summary(observed)), true)
end)

return test
