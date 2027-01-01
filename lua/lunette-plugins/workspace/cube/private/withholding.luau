-- Withholds pointing and fingertips from the panels that stand where the open switcher does. A fingertip reaches into the
-- volume without a ray, so the switcher's surface alone does not keep it from pressing a panel there. The wrist menu and
-- the other essential panels keep their input, with what they open, and so does a recovery surface.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local uiHost = require '@lunette-contracts/ui-host'

local withholding = {}

type Surface = interaction.Surface

-- Withholds input from everything but the surface until the effect ends. `host` is nil while no UI host runs.
function withholding.acquire(
  context: plugin.Context,
  service: interaction.Service,
  surface: Surface,
  host: uiHost.Service?
): plugin.Effect
  local essential: { [Surface]: boolean } = {}
  if host then
    for _, entry in host:panels() do
      local own = if entry.options.essential then entry.panel:surface() else nil
      if own then
        essential[own] = true
      end
    end
  end
  return service:suppressPointing(context, function(other: Surface): boolean
    if other == surface or (other.pickPriority or 0) > (surface.pickPriority or 0) then
      return false
    end
    -- An overlay belongs to the panel that it opened from, and a titlebar to the panel that it is attached to.
    local seen: { [Surface]: boolean } = {}
    local owner: Surface? = other
    while owner and not seen[owner] do
      if essential[owner] then
        return false
      end
      seen[owner] = true
      local redirect = owner.grabTarget
      owner = owner.above or (if redirect then redirect(owner) else nil)
    end
    return true
  end)
end

return withholding
