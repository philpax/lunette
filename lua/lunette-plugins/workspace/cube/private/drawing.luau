-- Draws the switcher: a darkened scene, then the tiles from the farthest to the nearest, then a line that says what a
-- choice does. The cursor is a thick bracket around its tile and the active workspace carries a label that says so, so
-- neither is told by colour alone. The caller has set the pass to the switcher's own space.
local theme = require '@lunette-contracts/theme'
local workspaces = require '@lunette-contracts/workspaces'
local readout = require '@lunette-plugins/graphics/readout'
local contents = require './contents'
local meshes = require './meshes'
local volume = require './volume'

local drawing = {}

export type View = {
  read shape: volume.Shape,
  read tiles: { read [number]: volume.Tile },
  read contents: contents.Contents,
  read cursor: vector,
  read focus: vector,
  read active: workspaces.Id,
  -- The cells that pointers hover.
  read hovered: { [vector]: boolean },
  read eye: vector,
  -- What a choice at the cursor does.
  read status: string,
  read dim: number,
  -- The most panels to draw in this frame.
  read panels: number,
  read colors: theme.Colors,
  -- Draws a panel at a pose in the pass's coordinates, a scale, and an opacity.
  read panel: (workspaces.Panel, Pass, Mat4, number, number) -> (),
}

-- How many of a tile's own panels and of the pinned panels to draw.
type Allowed = { own: number, pinned: number }
type Wanting = { read tile: volume.Tile, read own: number, read pinned: number, read distance: number }

-- Labels, as fractions of a tile's side.
local LABEL_HEIGHT, LABEL_TEXT, LABEL_MARGIN = 0.17, 0.1, 0.05
-- What is left of a tile for a miniature, between its floor and its top.
local ROOM = vector.pack(0.94, 0.72, 0.9)
local ROOM_CENTRE = vector.pack(0, 0.07, 0)
-- Content and labels show on tiles that are at least this present, and in full on tiles of the inner volume.
local CONTENT = 0.4
-- Metres from the eye to the sphere that darkens the scene, beyond everything within reach.
local SCENE = 20
-- Metres between a label's plate and its text.
local LIFT = 0.0008
-- How opaque a free tile and a floor are at most, so that a free tile stays fainter than an occupied one.
local FREE, FLOOR = 0.5, 0.6
-- A miniature or a label fainter than this is not drawn.
local FAINTEST = 0.03

-- The space that a miniature fits in, in metres.
function drawing.room(shape: volume.Shape): vector
  return ROOM * shape.tile
end

local function color(pass: Pass, value: theme.Color, opacity: number): ()
  pass:setColor(value[1], value[2], value[3], (value[4] or 1) * opacity)
end

-- The longest start of the text that fits the width, with dots where it is cut. The font has no ellipsis.
local function fit(font: Font, text: string, width: number): string
  if font:getWidth(text) <= width then
    return text
  end
  for count = (utf8.len(text) or 0) - 1, 1, -1 do
    local cut = string.sub(text, 1, (utf8.offset(text, count + 1) or 1) - 1) .. '...'
    if font:getWidth(cut) <= width then
      return cut
    end
  end
  return '...'
end

-- Darkens what is drawn already and forgets its depth, so that a panel within the volume does not hide the tiles.
local function scrim(pass: Pass, view: View): ()
  pass:setCullMode 'none'
  pass:setDepthTest()
  pass:setDepthWrite(true)
  color(pass, view.colors.surface, view.dim)
  pass:sphere(lovr.math.mat4():translate(view.eye):scale(SCENE, SCENE, SCENE), 16, 8)
  pass:setDepthTest 'gequal'
end

local function plate(
  pass: Pass,
  font: Font,
  text: string,
  centre: vector,
  width: number,
  side: number,
  fill: theme.Color,
  ink: theme.Color,
  opacity: number
): ()
  color(pass, fill, opacity)
  pass:plane(centre.x, centre.y, centre.z, width, side * LABEL_HEIGHT)
  local scale = side * LABEL_TEXT / font:getHeight()
  color(pass, ink, opacity)
  pass:text(
    fit(font, text, (width - side * LABEL_MARGIN * 2) / scale),
    centre.x,
    centre.y,
    centre.z + LIFT,
    scale,
    0,
    0,
    1,
    0,
    0,
    'center',
    'middle'
  )
end

local function occupied(
  pass: Pass,
  made: meshes.Meshes,
  view: View,
  font: Font,
  tile: volume.Tile,
  entry: contents.Entry,
  allowed: Allowed?
): ()
  local colors, side = view.colors, view.shape.tile
  local centre, opacity = tile.centre, tile.opacity
  local here = tile.cell == view.cursor
  color(pass, if here then colors.accent else colors.raised, if here then 1 else opacity * FLOOR)
  pass:draw(made.floor, centre.x, centre.y, centre.z, side)
  -- What stands on a thinned tile fades faster than its floor, which is enough to show that a tile is there.
  local detail = opacity * opacity * math.clamp((tile.presence - CONTENT) / (1 - CONTENT), 0, 1)
  if detail < FAINTEST then
    return
  end
  -- The farthest items come first, so the ones that a spent budget leaves out are the nearest to the user.
  local middle = centre + ROOM_CENTRE * side
  local own, pinned = if allowed then allowed.own else 0, if allowed then allowed.pinned else 0
  local left = entry.omitted
  for _, item in entry.items do
    if (if item.pinned then pinned else own) <= 0 then
      left += 1
      continue
    elseif item.pinned then
      pinned -= 1
    else
      own -= 1
    end
    local at = lovr.math.mat4():translate(middle):mul(item.pose)
    view.panel(item.surface, pass, at, item.scale, detail)
  end
  local front = centre.z + side / 2
  local name = (entry.name or contents.UNNAMED) .. (if left > 0 then ` (+{left} panels)` else '')
  plate(
    pass,
    font,
    name,
    vector.pack(centre.x, centre.y - side * (0.5 - LABEL_HEIGHT / 2), front),
    side,
    side,
    if here then colors.accent else colors.raised,
    if here then colors.accentInk elseif entry.name then colors.ink else colors.muted,
    detail
  )
  if entry.id == view.active then
    plate(
      pass,
      font,
      'Active',
      vector.pack(centre.x, centre.y + side * 0.5, front),
      side * 0.48,
      side,
      colors.ink,
      colors.surface,
      detail
    )
  end
end

-- How many panels each occupied tile draws: those nearest the middle of the volume take from the budget first. Every
-- tile takes its own panels before any takes a pinned one, so the copies of the pinned panels displace no other panel.
local function allot(view: View): { [volume.Tile]: Allowed }
  local wanting: { Wanting } = {}
  for _, tile in view.tiles do
    local entry = view.contents[tile.cell]
    if entry and tile.presence > CONTENT then
      local distance = vector.magnitude(tile.cell - view.focus)
      local pinned = 0
      for _, item in entry.items do
        pinned += if item.pinned then 1 else 0
      end
      table.insert(wanting, { tile = tile, own = #entry.items - pinned, pinned = pinned, distance = distance })
    end
  end
  table.sort(wanting, function(a: Wanting, b: Wanting): boolean
    return a.distance < b.distance
  end)
  local left = view.panels
  local allowed: { [volume.Tile]: Allowed } = {}
  for _, entry in wanting do
    local own = math.min(left, entry.own)
    allowed[entry.tile] = { own = own, pinned = 0 }
    left -= own
  end
  for _, entry in wanting do
    local pinned = math.min(left, entry.pinned)
    allowed[entry.tile].pinned = pinned
    left -= pinned
  end
  return allowed
end

function drawing.draw(pass: Pass, made: meshes.Meshes, view: View): ()
  local colors, side = view.colors, view.shape.tile
  local font = lovr.graphics.getDefaultFont()
  pass:setShader()
  pass:setMaterial(nil)
  pass:setBlendMode('alpha', 'alphamultiply')
  pass:setFont(font)
  scrim(pass, view)
  local allowed = allot(view)
  for _, tile in view.tiles do
    local entry = view.contents[tile.cell]
    local x, y, z = tile.centre.x, tile.centre.y, tile.centre.z
    if tile.cell == view.cursor then
      -- A backing keeps the tile behind the cursor's from being read as part of it.
      color(pass, colors.surface, 1)
      pass:plane(x, y, z - side / 2, side, side)
    end
    if entry then
      occupied(pass, made, view, font, tile, entry, allowed[tile])
    else
      -- Beyond the inner volume, free tiles fade faster than workspaces do, because there are always more of them.
      if tile.cell == view.cursor then
        color(pass, colors.accent, 1)
      else
        color(pass, colors.muted, tile.opacity * tile.presence * FREE)
      end
      pass:draw(made.free, x, y, z, side)
    end
    if tile.cell == view.cursor then
      color(pass, colors.accent, 1)
      pass:draw(made.cursor, x, y, z, side)
    elseif view.hovered[tile.cell] then
      color(pass, colors.ink, tile.opacity)
      pass:draw(made.hover, x, y, z, side)
    end
  end
  -- The line stands below the front of the volume and leans back towards the eye.
  local edge = view.shape.pitch + side / 2
  local at = vector.pack(0, -edge - side * 0.3, edge)
  local toward = view.eye - at
  local height = readout.height(vector.magnitude(toward))
  local transform = lovr.math
    .mat4()
    :translate(at)
    :rotate(-math.atan2(toward.y, math.max(toward.z, 1e-3)), 1, 0, 0)
    :scale(height, height, height)
  readout.draw(pass, transform, view.status, colors, font)
end

return drawing
