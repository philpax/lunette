-- Computes the workspace frame that a recenter gives from one sample of the head's pose in runtime space. The results
-- are new matrices that the caller keeps.

local recenter = {}

-- The heading of the head's view in the horizontal plane: the horizontal part of the view direction less its vertical
-- component along the head's up. Level, it is the view's own heading; looking straight up or down, where the view has
-- no horizontal part, it turns continuously to where the view would level out, so it neither jumps nor follows
-- tracking noise near vertical.
local function heading(head: Mat4): (number, number)
  local fx, fy, fz = head:mul(0, 0, -1, 0)
  local ux, _, uz = head:mul(0, 1, 0, 0)
  return fx - fy * ux, fz - fy * uz
end

-- The gravity-aligned frame: the head's horizontal position at the floor, turned to the head's heading.
function recenter.gravity(head: Mat4): Mat4
  local x, _, z = head:getPosition()
  local hx, hz = heading(head)
  return lovr.math.newMat4():translate(x, 0, z):rotate(math.atan2(-hx, -hz), 0, 1, 0)
end

-- The lying-down frame: the head's full orientation, with its origin an eye height below the head along the head's
-- up. Frame-space content assumes a floor origin with the eyes at that height, so it lands around the head as it does
-- for a user standing.
function recenter.lyingDown(head: Mat4, eyeHeight: number): Mat4
  return lovr.math.newMat4(head):translate(0, -eyeHeight, 0)
end

return recenter
