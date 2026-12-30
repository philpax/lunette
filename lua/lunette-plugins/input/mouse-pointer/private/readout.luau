-- The line of text that tells what the keyboard does now. It stands under the cursor, or ahead of the head while no cursor
-- shows.
local lunette = require '@lunette'
local theme = require '@lunette-contracts/theme'
local passState = require '@lunette-plugins/graphics/pass-state'
local line = require '@lunette-plugins/graphics/readout'
local facing = require '@lunette-plugins/manipulation/facing'

local readout = {}

local LABELS: { [string]: string } = { logo = 'Super', alt = 'Alt', control = 'Ctrl' }

-- Metres ahead of the head, and below its line of sight, while no cursor shows.
local DISTANCE, DROP = 1, 0.2

-- The text while the leader has armed lunette, which names the modifier that the next chord or mouse gesture counts as
-- held.
function readout.armed(modifier: lunette.ModifierName): string
  return LABELS[modifier] .. '+...'
end

-- Draws the text at the cursor's point, or without one ahead of the head's pose.
function readout.draw(pass: Pass, head: Mat4, cursor: vector?, text: string, colors: theme.Colors): ()
  local eyes = vector.pack(head:getPosition())
  local fx, fy, fz = head:mul(0, 0, -1, 0)
  local ux, uy, uz = head:mul(0, 1, 0, 0)
  local up = vector.normalize(vector.pack(ux, uy, uz))
  local at = cursor or eyes + vector.normalize(vector.pack(fx, fy, fz)) * DISTANCE - up * DROP
  local size = line.height(vector.magnitude(at - eyes))
  if cursor then
    at -= up * size * 2
  end
  local orientation = facing.toward(at, eyes, up, lovr.math.newMat4():rotate(head:getOrientation()))
  if orientation then
    passState.withRestore(pass, function(): ()
      line.draw(
        pass,
        facing.place(at, orientation, vector.pack(size, size, size)),
        text,
        colors,
        lovr.graphics.getDefaultFont()
      )
    end)
  end
end

return readout
