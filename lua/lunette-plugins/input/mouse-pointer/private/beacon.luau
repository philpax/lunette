-- Shows a user where the cursor is: rings that close in on it, and while it is out of view a trail of dots that leads to it
-- from where the user looks. Both draw over everything, because a panel can hide the way to the cursor. The beacon lasts
-- until the cursor has been in view for a moment, so a user who has to turn around for it still sees the rings.
local theme = require '@lunette-contracts/theme'
local passState = require '@lunette-plugins/graphics/pass-state'
local facing = require '@lunette-plugins/manipulation/facing'

local beacon = {}

-- Seconds that the cursor stays marked once it is in view, and in all when the user never looks at it.
beacon.SEEN = 1.2
beacon.LIMIT = 8
-- The cursor is in view within this many radians of the head's forward direction. A headset shows more than this, but
-- little of it is where the user looks.
beacon.VIEW = math.rad(20)

-- Radians of a ring's radius as it sets out and as it arrives, the seconds that it takes, and how many are on the way.
local FAR, NEAR = 0.16, 0.014
local CLOSING = 0.6
local RINGS = 2
-- Radians of a ring's thickness, of the dark edge on either side of it, and of the dots of the trail and between them.
local THICKNESS, EDGE = 0.0022, 0.0016
local DOT, STEP = 0.0045, 0.045
-- Radians between the head's forward direction and the first dot, and the rate at which light runs along the trail, in
-- dots a second.
local START, SPEED = 0.06, 14
-- Metres from the head at which the trail sets out. It ends at the cursor's distance.
local NEARBY = 1

export type Beacon = {
  showing: boolean,
  -- Seconds since it started, and seconds that the cursor has been in view.
  elapsed: number,
  seen: number,
}

function beacon.new(): Beacon
  return { showing = false, elapsed = 0, seen = 0 }
end

function beacon.start(state: Beacon): ()
  state.showing, state.elapsed, state.seen = true, 0, 0
end

-- Advances by seconds, with the angle in radians from the head's forward direction to the cursor.
function beacon.advance(state: Beacon, dt: number, apart: number): ()
  if not state.showing then
    return
  end
  state.elapsed += dt
  if apart <= beacon.VIEW then
    state.seen += dt
  end
  state.showing = state.seen < beacon.SEEN and state.elapsed < beacon.LIMIT
end

-- The directions of the trail's dots, as unit vectors, from near where the user looks to short of the rings. Empty while
-- the cursor is in view.
function beacon.trail(forward: vector, toward: vector): { vector }
  local dots: { vector } = {}
  local apart = vector.angle(forward, toward)
  if apart <= beacon.VIEW then
    return dots
  end
  local across = toward - forward * vector.dot(toward, forward)
  if vector.magnitude(across) < 1e-6 then
    -- The cursor is straight behind, so every way round is as short, and the trail goes round to the right.
    across = vector.cross(forward, vector.create(0, 1, 0))
    if vector.magnitude(across) < 1e-6 then
      across = vector.create(1, 0, 0)
    end
  end
  across = vector.normalize(across)
  local angle = START
  while angle < apart - FAR do
    dots[#dots + 1] = forward * math.cos(angle) + across * math.sin(angle)
    angle += STEP
  end
  return dots
end

-- Draws the beacon for a head at a pose and the cursor's point. `still` is whether the user asked for less motion, and
-- the rings then stand around the cursor instead of closing in.
function beacon.draw(state: Beacon, pass: Pass, head: Mat4, point: vector, colors: theme.Colors, still: boolean): ()
  local eyes = vector.create(head:getPosition())
  local outward = point - eyes
  local distance = vector.magnitude(outward)
  if not state.showing or distance < 1e-6 then
    return
  end
  local toward = outward / distance
  local fx, fy, fz = head:mul(0, 0, -1, 0)
  local ux, uy, uz = head:mul(0, 1, 0, 0)
  local forward = vector.normalize(vector.create(fx, fy, fz))
  local up = vector.normalize(vector.create(ux, uy, uz))
  local own = facing.orientation(head)
  local ink, edge = colors.accent, colors.surface

  local function shape(at: vector, draw: (Mat4) -> (), size: vector): ()
    local orientation = facing.toward(at, eyes, up, own)
    if orientation then
      draw(facing.place(at, orientation, size))
    end
  end

  passState.withRestore(pass, function(): ()
    pass:setShader()
    pass:setMaterial(nil)
    pass:setDepthTest()
    pass:setDepthWrite(false)
    pass:setBlendMode('alpha', 'alphamultiply')
    local function ring(radius: number, alpha: number): ()
      for _, layer in { { color = edge, thick = THICKNESS + EDGE * 2 }, { color = ink, thick = THICKNESS } } do
        local color = layer.color
        pass:setColor(color[1], color[2], color[3], alpha)
        shape(point, function(pose: Mat4): ()
          pass:torus(pose, 64, 6)
        end, vector.create(radius * 2, radius * 2, layer.thick) * distance)
      end
    end
    if still then
      ring(NEAR * 2, 1)
    else
      for index = 1, RINGS do
        local progress = (state.elapsed / CLOSING + (index - 1) / RINGS) % 1
        -- A ring slows as it arrives, so the eye ends on the cursor.
        local left = (1 - progress) ^ 2
        ring(NEAR + (FAR - NEAR) * left, math.min(progress * 4, 1))
      end
    end
    local dots = beacon.trail(forward, toward)
    for index, direction in dots do
      local along = index / #dots
      local at = eyes + direction * (NEARBY + (distance - NEARBY) * along)
      local reach = vector.magnitude(at - eyes)
      -- The light runs towards the cursor.
      local lit = if still then 1 else 1 - ((index - state.elapsed * SPEED) % 8) / 8 * 0.75
      for _, layer in { { color = edge, radius = DOT + EDGE }, { color = ink, radius = DOT } } do
        local color = layer.color
        pass:setColor(color[1], color[2], color[3], lit)
        shape(at, function(pose: Mat4): ()
          pass:circle(pose, 'fill', 0, 2 * math.pi, 16)
        end, vector.create(1, 1, 1) * layer.radius * reach)
      end
    end
  end)
end

return beacon
