-- Turns what the backdrop responds to into the numbers its two control-panel views draw from. The band skyline shows the
-- level and stereo balance that drive each curtain band, with a few seconds of history, and the sky model marks the
-- facing, the onset anchor and its hold, and each live onset around the head. Everything here is pure: it takes samples
-- and fills flat arrays that a draw sends as uniforms, which `shader` lays out.
local model = require '../rendering/model'

local scene = {}

-- What the backdrop observed in its last frame. A turn is a longitude in [0, 1), increasing to the viewer's left, with
-- 0.5 facing -z.
export type Observed = {
  frame: model.Frame,
  -- The analysed spectrum before smoothing, scaled by the response strength as the frame's spectrum is.
  raw: { number },
  facing: number?,
  -- The longitude onsets scatter about, which holds while the facing stays near it.
  anchor: number?,
}

-- The levels of the skyline's columns: `scene.COLUMNS` for each row, newest row first, and zero past the rows sampled.
export type History = { read levels: { number }, rows: number }

-- The backdrop's linear-light band colours.
export type Palette = {
  read bass: { read [number]: number },
  read mid: { read [number]: number },
  read treble: { read [number]: number },
}

-- The marks on a unit model of the sky, whose origin is the head. Each is `scene.MARK_NUMBERS` numbers: one end and the
-- radius, the other end and a zero, and a linear-light colour. A mark whose ends meet is a ball. The marks past `count`
-- are left over from an earlier update.
export type Markers = { read data: { number }, count: number, read sectors: number }

export type Pool = { read band: model.Band, read used: number, read size: number }

export type Summary = { read pools: { Pool }, read discarded: number, read silent: boolean }

-- History rows the skyline keeps, and how often it samples one, in seconds.
scene.ROWS = 24
scene.ROW_INTERVAL = 1 / 20
-- A column for the left channel and one for the right in each band.
scene.COLUMNS = model.SPECTRUM_BANDS * 2
scene.MARK_NUMBERS = 12

-- Where each band's onsets sit on the ground of the model, inner to outer like the curtain layers.
local BAND_RING = table.freeze { bass = 0.5, mid = 0.7, treble = 0.9 } :: { read [model.Band]: number }
local BANDS: { model.Band } = table.freeze({ 'bass', 'mid', 'treble' } :: { model.Band })
local unit: (number?) -> number
local bandColor: (Palette, model.Band) -> { read [number]: number }
local direction: (number, number) -> vector
local place: (Markers, vector, vector, number, number, number, number, number) -> ()

function scene.newHistory(): History
  return { levels = table.create(scene.ROWS * scene.COLUMNS, 0), rows = 0 }
end

-- Adds a row from the frame the backdrop drew to the front of the history, which forgets rows past `scene.ROWS`. A side
-- quieter than the other is lower in proportion, so a centred band has two equal columns.
function scene.push(history: History, frame: model.Frame): ()
  local levels = history.levels
  table.move(levels, 1, (scene.ROWS - 1) * scene.COLUMNS, scene.COLUMNS + 1)
  for band = 1, model.SPECTRUM_BANDS do
    local level = unit(frame.spectrum[band])
    local stereo = frame.stereo[band] or 0
    local balance = if level > 0 and stereo == stereo then math.clamp(stereo / level, -1, 1) else 0
    levels[band * 2 - 1] = level * (1 - math.max(balance, 0))
    levels[band * 2] = level * (1 + math.min(balance, 0))
  end
  history.rows = math.min(history.rows + 1, scene.ROWS)
end

-- Fills in the analysed level of each band, which its cap marks.
function scene.caps(raw: { read [number]: number }, into: { number }): { number }
  for band = 1, model.SPECTRUM_BANDS do
    into[band] = unit(raw[band])
  end
  return into
end

-- The most marks a model of this many sectors holds: their ticks, the anchor and its two bounds, the facing, the head,
-- and every onset the pools have room for.
function scene.capacity(sectors: number): number
  return sectors + 5 + model.MAX_WAVES
end

-- Marks with a tick at each sector's edge, which `scene.mark` keeps.
function scene.newMarkers(sectors: number): Markers
  local markers: Markers = { data = {}, count = 0, sectors = sectors }
  for sector = 0, sectors - 1 do
    local turn = (sector + 0.5) / sectors
    place(markers, direction(turn, 0.94), direction(turn, 1.08), 0.02, 1, 1, 1, 1)
  end
  return markers
end

-- Marks the ground of the model: the facing as a needle from the head, the anchor as a rod to the rim with two shorter
-- rods at the bounds of its hold, and a ball for each live onset on its band's ring, growing and fading with its age.
-- The accent is a theme colour, which is sRGB.
function scene.mark(
  markers: Markers,
  observed: Observed,
  palette: Palette,
  hold: number,
  accent: { read [number]: number }
): ()
  markers.count = markers.sectors
  local anchor = observed.anchor
  if anchor then
    local red, green, blue = lovr.math.gammaToLinear(accent[1], accent[2], accent[3])
    local alpha = accent[4] or 1
    place(markers, vector.zero, direction(anchor, 1.08), 0.03, red, green, blue, alpha)
    for side = -1, 1, 2 do
      local turn = anchor + side * hold / markers.sectors
      place(markers, direction(turn, 0.3), direction(turn, 1), 0.015, red, green, blue, alpha * 0.5)
    end
  end
  if observed.facing then
    place(markers, vector.zero, direction(observed.facing, 0.6), 0.04, 1, 1, 1, 1)
  end
  place(markers, vector.zero, vector.zero, 0.08, 1, 1, 1, 1)
  for _, wave in observed.frame.waves do
    local progress = if wave.lifetime > 0 then math.clamp(wave.age / wave.lifetime, 0, 1) else 1
    local at, color = direction(wave.position, BAND_RING[wave.band]), bandColor(palette, wave.band)
    local alpha = unit(wave.strength) * (1 - progress)
    place(markers, at, at, 0.06 + 0.1 * progress, color[1], color[2], color[3], alpha)
  end
end

-- How full each band's onset pool is, how many onsets a full pool skipped, and whether anything is sounding.
function scene.summary(observed: Observed): Summary
  local frame = observed.frame
  local used: { [model.Band]: number } = { bass = 0, mid = 0, treble = 0 }
  for _, wave in frame.waves do
    used[wave.band] += 1
  end
  local pools: { Pool } = {}
  for _, band in BANDS do
    table.insert(pools, { band = band, used = used[band], size = model.wavePools[band] })
  end
  local silent = #frame.waves == 0
  for band = 1, model.SPECTRUM_BANDS do
    silent = silent and unit(observed.raw[band]) == 0 and unit(frame.spectrum[band]) == 0
  end
  return { pools = pools, discarded = frame.discardedHops, silent = silent }
end

function scene.sameSummary(a: Summary, b: Summary): boolean
  if a.discarded ~= b.discarded or a.silent ~= b.silent then
    return false
  end
  for index, pool in a.pools do
    if pool.used ~= b.pools[index].used then
      return false
    end
  end
  return true
end

-- The summary as a caption.
function scene.caption(summary: Summary): string
  if summary.silent then
    return 'Silent.'
  end
  local parts: { string } = {}
  for _, pool in summary.pools do
    table.insert(parts, `{pool.band} {pool.used}/{pool.size}`)
  end
  local text = 'Onsets: ' .. table.concat(parts, ', ')
  return if summary.discarded > 0 then `{text}; {summary.discarded} skipped by full pools` else text
end

unit = function(value: number?): number
  return if value and value == value then math.clamp(value, 0, 1) else 0
end

bandColor = function(palette: Palette, band: model.Band): { read [number]: number }
  return if band == 'bass' then palette.bass elseif band == 'mid' then palette.mid else palette.treble
end

-- A longitude's direction is (sin, 0, cos) of its angle, as the backdrop's shaders place it.
direction = function(turn: number, distance: number): vector
  local angle = turn * 2 * math.pi
  return vector.create(math.sin(angle) * distance, 0, math.cos(angle) * distance)
end

-- Writes the next mark.
place = function(
  markers: Markers,
  from: vector,
  to: vector,
  radius: number,
  red: number,
  green: number,
  blue: number,
  alpha: number
): ()
  local data, base = markers.data, markers.count * scene.MARK_NUMBERS
  data[base + 1], data[base + 2], data[base + 3], data[base + 4] = from.x, from.y, from.z, radius
  data[base + 5], data[base + 6], data[base + 7], data[base + 8] = to.x, to.y, to.z, 0
  data[base + 9], data[base + 10], data[base + 11], data[base + 12] = red, green, blue, alpha
  markers.count += 1
end

return scene
