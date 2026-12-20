-- Which cursor shows over a target: the lunette cursor that the plugin draws, the image that the client under the
-- cursor requested, or none, because the client hides its cursor or a monitor mirror's image carries the host cursor.
-- Each kind of target has its own policy. The requested policy shows what the target requests. Over a window panel
-- that is the cursor the client set for the mouse's seat: its image, nothing for a hidden cursor, and the lunette
-- cursor where the client leaves the cursor to the compositor. Over a monitor mirror it is the host cursor where the
-- mirror's image carries it, and the lunette cursor where capture leaves it out. A toolkit panel requests no cursor,
-- so it shows the lunette cursor. An input-locked target takes no pointer input, so neither its client's cursor nor
-- the host cursor follows the mouse there, and it shows the lunette cursor. The lunette cursor is a disc with an
-- outline.
local lunette = require '@lunette'
local theme = require '@lunette-contracts/theme'
local vocabulary = require '@lunette-contracts/vocabulary'
local passState = require '@lunette-plugins/graphics/pass-state'

local appearance = {}

export type Policy = 'requested' | 'lunette'
export type MirrorPolicy = Policy | 'host'

export type Policies = {
  read windowCursor: Policy,
  read mirrorCursor: MirrorPolicy,
  read toolkitCursor: Policy,
}

-- A client's cursor image: its size in surface coordinates, the hotspot that sits at the pointer from its top-left
-- corner, the part of its texture that it shows, and this frame's texture.
export type Image = {
  read width: number,
  read height: number,
  read hotspotX: number,
  read hotspotY: number,
  read crop: lunette.Crop,
  read texture: Texture | false,
  read opaque: boolean,
}

export type Shown = { read kind: 'lunette' } | { read kind: 'none' } | { read kind: 'image', read image: Image }

-- The lunette cursor, which also shows over every target during a manipulation.
local LUNETTE: Shown = { kind = 'lunette' }
table.freeze(LUNETTE)
appearance.LUNETTE = LUNETTE
local NONE: Shown = { kind = 'none' }
table.freeze(NONE)

-- What shows over a surface, or over empty space for nil. `seat` is the mouse's seat, whose cursor the client under
-- it sets.
function appearance.shown(policies: Policies, surface: vocabulary.Surface?, seat: lunette.Seat): Shown
  if not surface or surface.locked then
    return LUNETTE
  end
  if surface.kind == 'monitor' then
    if policies.mirrorCursor == 'lunette' or surface.source.hostCursor ~= 'embedded' then
      return LUNETTE
    end
    return NONE
  end
  if surface.kind ~= 'window' or policies.windowCursor ~= 'requested' or seat.dead then
    return LUNETTE
  end
  local cursor = seat:getCursor()
  if not cursor then
    return LUNETTE
  elseif cursor.kind == 'hidden' then
    return NONE
  elseif cursor.kind == 'image' then
    -- An image that this frame cannot draw stands as the lunette cursor, so the cursor does not vanish.
    if cursor.texture and cursor.width > 0 and cursor.height > 0 then
      return { kind = 'image', image = cursor }
    end
  end
  return LUNETTE
end

-- Draws the lunette cursor. The outline draws first and the cursor over it, with no depth test, so the pair reads as a
-- disc with a ring from any side.
function appearance.draw(
  pass: Pass,
  position: vector,
  radius: number,
  color: theme.Color,
  outline: number,
  ring: theme.Color
): ()
  local x, y, z = vector.unpack(position)
  passState.withRestore(pass, function()
    pass:setShader()
    pass:setMaterial(nil)
    pass:setDepthTest()
    pass:setDepthWrite(false)
    if outline > 0 then
      pass:setColor(ring[1], ring[2], ring[3], ring[4])
      pass:sphere(x, y, z, radius + outline)
    end
    pass:setColor(color[1], color[2], color[3], color[4])
    pass:sphere(x, y, z, radius)
  end)
end

return appearance
