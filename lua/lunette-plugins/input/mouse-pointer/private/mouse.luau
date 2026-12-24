-- Makes the mouse's interaction pointer together with the seat it drives, and ends them together.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local config = require '../config'

local mouse = {}

export type Mouse = {
  read pointer: interaction.Pointer,
  read seat: lunette.Seat,
}

-- The pointer's own seat gives native windows a separate pointer and keyboard focus from the controllers. The wheel
-- reaches the pointer as a rate over the frame, so the scroll scale converts a wheel unit to pixels and the push scale
-- converts it to a change of distance, with no dead zone.
function mouse.new(
  context: plugin.Context,
  settings: config.Settings,
  resting: () -> (interaction.Surface?, number?, number?)
): Mouse
  local interactionService: interaction.Service = context:require(interaction.capability)
  local made = context:resource(context, function(): (Mouse, () -> ())
    local seat = lunette.newSeat { name = 'mouse' }
    local ok, pointer = pcall(function(): interaction.Pointer
      return interactionService:newPointer(context, {
        kind = 'mouse',
        seat = seat,
        resting = resting,
        tuning = { scrollScale = settings.scrollScale, scrollDeadZone = 0, reachScale = settings.pushScale },
      })
    end)
    if not ok then
      seat:destroy()
      error(pointer, 0)
    end
    local created: Mouse = { pointer = pointer, seat = seat }
    return created,
      function()
        local released, failure = pcall(function()
          pointer:destroy()
        end)
        if not seat.dead then
          seat:destroy()
        end
        if not released then
          error(failure, 0)
        end
      end
  end)
  return made
end

return mouse
