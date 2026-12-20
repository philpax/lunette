-- Which cursor shows over a target: the lunette cursor that the plugin draws, or the host cursor embedded in a monitor
-- mirror's captured image, in which case the plugin draws none. Each kind of target has its own policy. The requested
-- policy shows the cursor image that the target requests. The native layer reports neither a client's seat cursor nor
-- the capture source's cursor metadata, so a window or toolkit panel shows the lunette cursor under it, and a mirror
-- shows the host cursor in its image. The lunette cursor is a disc with an outline.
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

export type Shown = 'lunette' | 'host'

-- The cursor that shows over a surface, or over empty space for nil.
function appearance.shown(policies: Policies, surface: vocabulary.Surface?): Shown
  if surface and surface.kind == 'monitor' then
    return if policies.mirrorCursor == 'lunette' then 'lunette' else 'host'
  end
  return 'lunette'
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
