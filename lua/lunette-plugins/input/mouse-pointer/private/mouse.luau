-- Makes the interaction pointer that the mouse drives.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local config = require '../config'

local mouse = {}

export type Mouse = {
  read pointer: interaction.Pointer,
  read seat: lunette.Seat,
}

-- The wheel reaches the pointer as a rate over the frame, so the scroll scale converts a wheel unit to pixels and the push
-- scale converts it to a change of distance, with no dead zone.
--
-- The mouse and the keyboard use the default seat. Chromium, and so every Electron application, binds only the first seat
-- that the compositor advertises, which is the default one, and it receives nothing from any other. The host clipboard is
-- bridged to that seat as well. The controllers have seats of their own, so their hover and focus stay apart.
--
-- Answers nil while the compositor has no seat yet.
function mouse.new(
  context: plugin.Context,
  settings: config.Settings,
  resting: (boolean?) -> (interaction.Surface?, number?, number?)
): Mouse?
  local seat = lunette.defaultSeat()
  if not seat then
    return nil
  end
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
