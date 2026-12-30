-- Makes the mouse's seat, and the interaction pointer that drives it once the mouse moves.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local config = require '../config'

local mouse = {}

export type Mouse = {
  read pointer: interaction.Pointer,
  read seat: lunette.Seat,
}

-- The mouse's own seat, which gives native windows a separate pointer and keyboard focus from the controllers. A GTK
-- client uses only the seats that exist when it starts, so the seat is made before any client runs rather than with the
-- pointer. A client that missed it would receive neither the mouse nor the keyboard.
function mouse.seat(context: plugin.Context): lunette.Seat
  return (
    context:resource(context, function(): (lunette.Seat, () -> ())
      local seat = lunette.newSeat { name = 'mouse' }
      return seat, function(): ()
        if not seat.dead then
          seat:destroy()
        end
      end
    end)
  )
end

-- The wheel reaches the pointer as a rate over the frame, so the scroll scale converts a wheel unit to pixels and the push
-- scale converts it to a change of distance, with no dead zone.
function mouse.new(
  context: plugin.Context,
  seat: lunette.Seat,
  settings: config.Settings,
  resting: (boolean?) -> (interaction.Surface?, number?, number?)
): Mouse
  local interactionService: interaction.Service = context:require(interaction.capability)
  local pointer = interactionService:newPointer(context, {
    kind = 'mouse',
    seat = seat,
    resting = resting,
    tuning = {
      scrollScale = settings.scrollScale,
      toolkitScrollScale = settings.toolkitScrollScale,
      scrollDeadZone = 0,
      reachScale = settings.pushScale,
    },
  })
  return { pointer = pointer, seat = seat }
end

return mouse
