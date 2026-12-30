-- The face action, which a panel's context menu offers through the menu contract. It turns the panel to face the head's
-- position with roll from the workspace frame's up, which clears the orientation offset that grabs keep. It runs as a
-- session that commits at once, so the transform lock refuses it and the history records it. Its proposal is a
-- restore, which skips the registered stages and passes only the target's limits.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local menu = require '@lunette-contracts/menu'
local facing = require '@lunette-plugins/manipulation/facing'

local face = {}

export type Host = {
  read service: interaction.Service,
  read owner: plugin.Context,
  -- The head's position in the workspace frame, or nil while the head is not tracked.
  read head: () -> vector?,
  read up: vector,
}

-- The pose that faces the head, or nil when there is nothing to change.
function face.pose(pose: Mat4, head: vector, up: vector): Mat4?
  local position = facing.position(pose)
  local toward = facing.toward(position, head, up, facing.orientation(pose))
  return if toward then facing.place(position, toward, facing.scale(pose)) else nil
end

-- Turns the surface's target to face the head. Answers whether a session ran.
function face.run(host: Host, surface: interaction.Surface): boolean
  local target = host.service:targetFor(surface)
  local control = if target then host.service:begin(host.owner, { target = target }) else nil
  if not target or not control then
    return false
  end
  local pose, head = target:state().pose, host.head()
  local faced = if pose and head then face.pose(pose, head, host.up) else nil
  if faced then
    control:propose({ pose = faced }, 'restore')
  end
  control:commit()
  return true
end

-- The child activation that contributes the action while a menu provider runs.
function face.definition(host: Host): plugin.Definition<{}>
  return plugin.consumer<<{}, {}>>({
    name = 'desktop/grab/face',
    requires = { menu.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local menus: menu.Service = child:require(menu.capability)
      menus:registerPanelAction(child, {
        id = 'desktop/grab/face',
        label = 'Face',
        group = 'Transform',
        offers = function(surface: interaction.Surface): boolean
          return host.service:targetFor(surface) ~= nil
        end,
        disabledReason = function(surface: interaction.Surface): string?
          return if surface.transformLocked == true then 'the panel is locked' else nil
        end,
        run = function(surface: interaction.Surface): ()
          face.run(host, surface)
        end,
      })
    end,
  }).definition
end

return face
