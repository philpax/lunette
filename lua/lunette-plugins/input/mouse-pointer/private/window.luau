-- The desktop simulator's window shows the head's view, so the cursor follows the window's own cursor there: its ray
-- passes through the window point under it. After a manipulation, whose motion arrives in relative mode, the cursor
-- sits away from the window's cursor. It then keeps that offset rather than jumping, and the offset shrinks by part of
-- each later movement until the two meet.
local window = {}

-- An aim relative to the head: yaw turns right and pitch turns up from the head's forward direction, in radians.
export type Aim = {
  read yaw: number,
  read pitch: number,
}

-- The view's half-angles in radians, as `lovr.headset.getViewAngles` reports them: each is positive away from the
-- view's centre.
export type View = {
  read left: number,
  read right: number,
  read up: number,
  read down: number,
}

-- The share of each movement by which the offset from the window's cursor shrinks.
window.CONVERGENCE = 0.5

-- The view the desktop simulator shows in its window, or nil while a headset session runs. LÖVR answers the
-- simulator's view angles from the window.
function window.view(): View?
  local headset = lovr.headset
  if not headset or headset.isActive() then
    return nil
  end
  local left, right, up, down = headset.getViewAngles(1)
  if not left or not right or not up or not down then
    return nil
  end
  return { left = left, right = right, up = up, down = down }
end

-- The aim through a point of the window, which shows the view: x and y are window pixels with y downward. A point
-- outside the window aims past the view's edge.
function window.aimAt(x: number, y: number, width: number, height: number, view: View): Aim
  local u, v = x / width, y / height
  local tx = -math.tan(view.left) + u * (math.tan(view.right) + math.tan(view.left))
  local ty = math.tan(view.up) - v * (math.tan(view.up) + math.tan(view.down))
  return table.freeze {
    yaw = math.atan(tx),
    pitch = math.atan2(ty, math.sqrt(1 + tx * tx)),
  }
end

-- The runtime-space direction of an aim from the head's pose.
function window.directionOf(head: Mat4, aim: Aim): vector
  local cosine = math.cos(aim.pitch)
  local x, y, z = head:mul(math.sin(aim.yaw) * cosine, math.sin(aim.pitch), -math.cos(aim.yaw) * cosine, 0)
  return vector.normalize(vector.pack(x, y, z))
end

-- The aim of a runtime-space direction from the head's pose.
function window.aimOf(head: Mat4, direction: vector): Aim
  local x, y, z = lovr.math.mat4(head):invert():mul(direction.x, direction.y, direction.z, 0)
  local length = math.sqrt(x * x + y * y + z * z)
  return table.freeze {
    yaw = math.atan2(x, -z),
    pitch = math.asin(math.clamp(y / length, -1, 1)),
  }
end

-- The offset of one aim from another, its yaw the shorter way round, so converging never sweeps the cursor round the
-- long way.
function window.offset(from: Aim, to: Aim): Aim
  local yaw = (to.yaw - from.yaw) % (2 * math.pi)
  if yaw > math.pi then
    yaw -= 2 * math.pi
  end
  return table.freeze { yaw = yaw, pitch = to.pitch - from.pitch }
end

-- An aim moved by an offset.
function window.add(aim: Aim, offset: Aim): Aim
  return table.freeze { yaw = aim.yaw + offset.yaw, pitch = aim.pitch + offset.pitch }
end

-- Whether two head poses are the same, so an aim from one still holds from the other.
function window.samePose(first: Mat4, second: Mat4): boolean
  local a, b = { first:unpack(true) }, { second:unpack(true) }
  for index = 1, #a do
    if math.abs(a[index] - b[index]) > 1e-9 then
      return false
    end
  end
  return true
end

-- The offset after the window's cursor moved from one aim to another: shorter by the movement's share, and nil once
-- it is gone.
function window.converge(offset: Aim, from: Aim, to: Aim): Aim?
  local moved = math.sqrt((to.yaw - from.yaw) ^ 2 + (to.pitch - from.pitch) ^ 2)
  local length = math.sqrt(offset.yaw ^ 2 + offset.pitch ^ 2)
  local remaining = length - moved * window.CONVERGENCE
  if remaining <= 1e-6 then
    return nil
  end
  local scale = remaining / length
  return table.freeze { yaw = offset.yaw * scale, pitch = offset.pitch * scale }
end

return window
