-- Computes the workspace frame that a recenter gives from one sample of the head's pose in runtime space. The results
-- are new matrices that the caller keeps.

local recenter = {}

-- Below this length a horizontal direction has no reliable heading.
local LEVEL = 1e-3

-- The heading of the head's view in the horizontal plane. Looking straight up or down leaves the view no horizontal
-- part, and the head's up then points where the view would level out: forward when looking down, backward when
-- looking up.
local function heading(head: Mat4): (number, number)
  local fx, fy, fz = head:mul(0, 0, -1, 0)
  if fx * fx + fz * fz > LEVEL * LEVEL then
    return fx, fz
  end
  local ux, _, uz = head:mul(0, 1, 0, 0)
  local sign = if fy > 0 then -1 else 1
  return ux * sign, uz * sign
end

-- The gravity-aligned frame: the head's horizontal position at the floor, turned to the head's heading.
function recenter.gravity(head: Mat4): Mat4
  local x, _, z = head:getPosition()
  local fx, fz = heading(head)
  return lovr.math.newMat4():translate(x, 0, z):rotate(math.atan2(-fx, -fz), 0, 1, 0)
end

-- The frame a recenter gives in the runtime space the head was sampled in. The lying-down frame is the head's pose
-- itself, so its origin is the head and its up points towards the crown.
function recenter.frame(head: Mat4, lyingDown: boolean): Mat4
  if lyingDown then
    return lovr.math.newMat4(head)
  end
  return recenter.gravity(head)
end

-- The same frame relative to the origin that a runtime recenter moves to, which is the gravity-aligned frame at the
-- head that was sampled before the recenter. Without the lying-down setting it is the default frame.
function recenter.relative(head: Mat4, lyingDown: boolean): Mat4
  local origin = recenter.gravity(head)
  return lovr.math.newMat4(origin):invert():mul(recenter.frame(head, lyingDown))
end

return recenter
