-- Holds a modified primary press until the mouse leaves the grab dead zone or releases the button.
local interaction = require '@lunette-contracts/interaction'
local facing = require '@lunette-plugins/manipulation/facing'
local hold = require './hold'

local primary = {}

type Reach = 'within' | 'beyond'
type Surface = interaction.Surface

type Press = {
  read pointer: interaction.Pointer,
  read input: interaction.Input,
  read track: (interaction.PrimaryTrack) -> (),
  read additive: boolean,
  read surface: Surface?,
  read target: interaction.Target?,
  read distance: number?,
}

export type Drag = {
  read pointer: interaction.Pointer,
  read surface: Surface?,
  read target: interaction.Target?,
  read distance: number?,
  read effective: Mat4,
  read direct: Mat4,
}

type Host = {
  read poseOf: (interaction.Input, Reach) -> Mat4?,
  read reachThreshold: number,
  read frameRevision: () -> number,
  read click: (Surface?, boolean) -> (),
  read drag: (Drag, interaction.Input) -> (),
}

function primary.new(host: Host): (Press) -> ()
  return function(press: Press): ()
    local pointer, surface, distance = press.pointer, press.surface, press.distance
    local reach: Reach = if distance and distance <= host.reachThreshold then 'within' else 'beyond'
    local effective, direct = host.poseOf(press.input, 'beyond'), host.poseOf(press.input, 'within')
    local drag: Drag? = if effective and direct
      then {
        pointer = pointer,
        surface = surface,
        target = press.target,
        distance = distance,
        -- The frame follower returns temporary matrices. These outlive the press sample.
        effective = lovr.math.newMat4(effective),
        direct = lovr.math.newMat4(direct),
      }
      else nil
    local reference = if drag then (if reach == 'within' then drag.direct else drag.effective) else nil
    local origin = if reference then facing.position(reference) else nil
    local turn = if reference then facing.orientation(reference) else nil
    local revision = host.frameRevision()
    press.track(function(input: interaction.Input): boolean
      if host.frameRevision() ~= revision or (surface and surface.dead) then
        return false
      end
      local pose = host.poseOf(input, reach)
      if drag and origin and turn and pose and hold.outside(origin, turn, pose, pointer.tuning) then
        host.drag(drag, input)
        return false
      end
      if input.buttons.left ~= true then
        host.click(surface, press.additive)
        return false
      end
      return true
    end)
  end
end

return primary
