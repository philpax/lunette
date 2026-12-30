-- The wheel gestures over a panel: with the lunette modifier a notch changes the panel's depth, and with Shift as well
-- its scale, through one coalescing session that holds key routing. Inside that session a notch matches without the
-- lunette modifier. A burst keeps the pose and the width that its notches reached before any assist, so a snap does
-- not hold back the next notch. docs/development/ui/manipulation.md#coarse-manipulation specifies the mapping.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local mouse = require './mouse'

local wheel = {}

type Pointer = interaction.Pointer
type Control = interaction.SessionControl
type Target = interaction.Target

-- What the wheel reads from direct grab.
export type Host = {
  read service: interaction.Service,
  read owner: plugin.Context,
  read scaleStep: number,
  -- The cursor's position in the workspace frame, or nil without a pose.
  read origin: (interaction.Input) -> vector?,
  -- Whether a notch inside a live burst scales, when the lunette modifier no longer says so.
  read scaling: () -> boolean,
}

-- The coalescing session of the wheel gestures, which at most one target has, because it holds key routing.
type Burst = { control: Control, target: Target, pose: Mat4?, width: number? }

-- Answers the step of one notch over a target, given the gesture that the held modifiers make. The step answers whether
-- it took the notch, so a gesture that it leaves was refused.
function wheel.new(host: Host): (Pointer, interaction.Input, Target?, interaction.RefusedAction?) -> boolean
  local current: Burst? = nil

  local function begin(target: Target): Burst?
    local before = current
    if before and before.control.session.live then
      before.control:commit()
    end
    local begun = host.service:begin(host.owner, {
      target = target,
      keyRouting = true,
      coalesce = true,
      onEnded = function(ended: Control, _ending: interaction.Ending): ()
        local now = current
        if now and now.control == ended then
          current = nil
        end
      end,
    })
    if not begun then
      return nil
    end
    local made: Burst = { control = begun, target = target }
    current = made
    return made
  end

  return function(
    pointer: Pointer,
    input: interaction.Input,
    target: Target?,
    action: interaction.RefusedAction?
  ): boolean
    local steps = (input.scrollY or 0) * (input.dt or 0)
    if steps == 0 then
      -- A sideways movement steps nothing, and with the lunette modifier it scrolls nothing either.
      return action ~= nil
    end
    local origin = host.origin(input)
    if not target or not origin then
      return false
    end
    local burst = current
    local live = burst ~= nil and burst.control.session.live and host.service:sessionOf(target) == burst.control.session
    if not action and not live then
      return false
    end
    local scaling = if action then action == 'scale' else host.scaling()
    local gesture = if live and burst then burst else begin(target)
    if not gesture then
      return false
    end
    local start = gesture.control.session.start
    if scaling then
      local width = gesture.width or start.scale
      if width then
        local scaled = mouse.scale(width, steps, host.scaleStep, pointer.tuning)
        gesture.width = scaled
        gesture.control:propose { scale = scaled }
      end
    else
      local at = gesture.pose or start.pose
      local moved = if at then mouse.depth(at, origin, steps, pointer.tuning) else nil
      if moved then
        gesture.pose = moved
        gesture.control:propose { pose = moved }
      end
    end
    return true
  end
end

return wheel
