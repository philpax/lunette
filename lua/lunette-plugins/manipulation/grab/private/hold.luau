-- How one interactor holds a grabbed target, in the workspace frame. Under the facing policy the target keeps its
-- position relative to the interactor, turns to face the head's position, and keeps the orientation offset it had
-- from that facing at the start; under rigid follow it keeps its whole pose relative to the interactor. The depth axis
-- moves it along the interactor's ray at a speed proportional to its depth, and the yaw axis turns it about the
-- frame's up. A target carried overhead keeps its roll, which eases back to the frame's up once it leaves. A pinch
-- beyond reach places it at the hand's distance from the head scaled by their ratio at the start, in the manner of
-- HOMER. docs/development/ui/manipulation.md#direct-grab specifies the policy.
local vocabulary = require '@lunette-contracts/vocabulary'
local facing = require '@lunette-plugins/manipulation/facing'

local hold = {}

type Tuning = vocabulary.Tuning

export type Mode = 'facing' | 'rigid'

-- Where the head is and which way is up, in the workspace frame. Without a head the target keeps its orientation.
export type View = {
  read head: vector?,
  read up: vector,
}

export type Hold = {
  read mode: Mode,
  -- The target's position in the interactor's space.
  read anchor: vector,
  -- The target's pose relative to the interactor, which rigid follow keeps.
  read relative: Mat4,
  -- The orientation offset from facing, the last facing orientation, whose roll holds within the cone, and the last
  -- orientation, which the target keeps while it has nothing to face.
  read offset: Mat4,
  read last: Mat4,
  read orientation: Mat4,
  -- Whether the last facing orientation's roll is one that the target kept overhead, rather than the frame's up.
  read rolled: boolean,
  read scale: vector,
  -- The interactor's position and orientation at the start, which the dead zone measures from, until the hold first
  -- moves.
  read origin: vector,
  read turn: Mat4,
  read moving: boolean,
}

type Fields = {
  mode: Mode,
  anchor: vector,
  relative: Mat4,
  offset: Mat4,
  last: Mat4,
  orientation: Mat4,
  rolled: boolean,
  scale: vector,
  origin: vector,
  turn: Mat4,
  moving: boolean,
}

-- A roll kept overhead decays towards the frame's up at this rate a second, and turns no faster than this many radians
-- a second, so a target carried through the zenith never turns over at once.
local ROLL_RATE = 4
local ROLL_SPEED = math.pi
-- A roll within this many radians of the frame's up has returned.
local ROLL_DONE = 1e-3

local function holdOf(fields: Fields): Hold
  return table.freeze(fields)
end

-- A changeable copy. The matrices are shared, and nothing changes a matrix in place once a hold holds it.
local function copy(current: Hold): Fields
  return {
    mode = current.mode,
    anchor = current.anchor,
    relative = current.relative,
    offset = current.offset,
    last = current.last,
    orientation = current.orientation,
    rolled = current.rolled,
    scale = current.scale,
    origin = current.origin,
    turn = current.turn,
    moving = current.moving,
  }
end

-- Begins a hold of a target at `pose` by an interactor at `interactor`. A hold that is already moving, such as one
-- rebased after a mode change, passes `moving` so the dead zone does not hold it again.
function hold.start(interactor: Mat4, pose: Mat4, view: View, mode: Mode, moving: boolean?): Hold
  local position = facing.position(pose)
  local orientation = facing.orientation(pose)
  local head = view.head
  local toward = if head then facing.toward(position, head, view.up, orientation) else nil
  local inverse = lovr.math.newMat4(interactor):invert()
  return holdOf {
    mode = mode,
    anchor = inverse:mul(position),
    relative = lovr.math.newMat4(inverse):mul(pose),
    offset = if toward then facing.offset(toward, orientation) else lovr.math.newMat4(),
    last = toward or orientation,
    orientation = orientation,
    rolled = head ~= nil and facing.overhead(position, head, view.up),
    scale = facing.scale(pose),
    origin = facing.position(interactor),
    turn = facing.orientation(interactor),
    moving = moving == true,
  }
end

-- Begins the hold again at the target's current pose in another mode, keeping where the dead zone measures from and
-- whether the hold has moved.
function hold.rebase(current: Hold, interactor: Mat4, pose: Mat4, view: View, mode: Mode): Hold
  local fields = copy(hold.start(interactor, pose, view, mode))
  fields.origin, fields.turn, fields.moving = current.origin, current.turn, current.moving
  return holdOf(fields)
end

-- The position that the hold places the target at. `homer` is the ratio of the target's distance from the head to the
-- hand's at the start of a pinch beyond reach.
local function placed(current: Hold, interactor: Mat4, view: View, homer: number?): vector
  local position = interactor:mul(current.anchor)
  local head = view.head
  if not homer or not head then
    return position
  end
  local outward = position - head
  local distance = vector.magnitude(outward)
  if distance <= 0 then
    return position
  end
  local reach = vector.magnitude(facing.position(interactor) - head) * homer
  return head + outward / distance * reach
end

-- Whether the interactor has left the dead zone: moved by more than its distance in metres, or turned by more than
-- the same number of radians.
function hold.outside(origin: vector, turn: Mat4, interactor: Mat4, tuning: Tuning): boolean
  local displacement = facing.position(interactor) - origin
  if vector.dot(displacement, displacement) > tuning.grabDeadZone ^ 2 then
    return true
  end
  local change = facing.orientation(interactor):mul(lovr.math.newMat4(turn):invert())
  return (change:getOrientation()) > tuning.grabDeadZone
end

-- The facing orientation of a target at the position after `dt` seconds, and whether its roll is still one that it kept
-- overhead. Overhead the roll stays, and from there it eases back to the frame's up.
local function faced(current: Hold, position: vector, view: View, dt: number): (Mat4?, boolean)
  local head = view.head
  if not head then
    return nil, current.rolled
  end
  local overhead = facing.overhead(position, head, view.up)
  local level = facing.toward(position, head, view.up, current.last)
  if overhead or not current.rolled or not level then
    return level, overhead or (level == nil and current.rolled)
  end
  local carried = facing.carried(position, head, current.last)
  if not carried then
    return level, false
  end
  local front = vector.normalize(head - position)
  local roll = facing.twist(level, carried, front)
  local size = math.abs(roll)
  local left = math.max(size * math.exp(-ROLL_RATE * dt), size - ROLL_SPEED * dt)
  if left < ROLL_DONE then
    return level, false
  end
  return facing.turn(level, front, math.sign(roll) * left), true
end

-- Answers the hold and the pose the target follows after `dt` seconds. The target stays put, and the pose is nil,
-- until the interactor first leaves the dead zone around where it started.
function hold.follow(
  current: Hold,
  interactor: Mat4,
  view: View,
  tuning: Tuning,
  dt: number,
  homer: number?
): (Hold, Mat4?)
  local moving = current.moving
  if not moving then
    if not hold.outside(current.origin, current.turn, interactor, tuning) then
      return current, nil
    end
    moving = true
  end
  if current.mode == 'rigid' then
    local pose = lovr.math.newMat4(interactor):mul(current.relative)
    local next = copy(current)
    next.moving = true
    next.orientation = facing.orientation(pose)
    return holdOf(next), pose
  end
  local position = placed(current, interactor, view, homer)
  local toward, rolled = faced(current, position, view, dt)
  local next = copy(current)
  next.moving = moving
  next.rolled = rolled
  if toward then
    next.last = toward
    next.orientation = lovr.math.newMat4(toward):mul(current.offset)
  end
  return holdOf(next), facing.place(position, next.orientation, current.scale)
end

-- Moves the hold along the interactor's ray, its -Z axis, by the depth axis's output over `dt` seconds, at a speed
-- proportional to the target's depth and within the reach limits.
function hold.push(current: Hold, output: number, dt: number, tuning: Tuning): Hold
  if dt <= 0 or output == 0 then
    return current
  end
  local depth = if current.mode == 'rigid' then -select(3, current.relative:getPosition()) else -current.anchor.z
  local base = math.max(depth, tuning.reachMinimum)
  local wanted = base * math.exp(output * tuning.reachScale * dt)
  local moved = facing.reach(depth, wanted, tuning.reachMinimum, tuning.reachMaximum) - depth
  if moved == 0 then
    return current
  end
  local next = copy(current)
  next.moving = true
  next.anchor = current.anchor - vector.pack(0, 0, moved)
  next.relative = lovr.math.newMat4():translate(0, 0, -moved):mul(current.relative)
  return holdOf(next)
end

-- Turns the held target by an angle in radians about the frame's up through its position.
function hold.turn(current: Hold, interactor: Mat4, view: View, angle: number): Hold
  if angle == 0 then
    return current
  end
  local turn = lovr.math.newMat4():rotate(angle, vector.unpack(view.up))
  local next = copy(current)
  next.moving = true
  if current.mode == 'rigid' then
    local pose = lovr.math.newMat4(interactor):mul(current.relative)
    local turned = facing.turn(pose, view.up, angle)
    next.relative = lovr.math.newMat4(interactor):invert():mul(turned)
    next.orientation = facing.orientation(turned)
  else
    local orientation = lovr.math.newMat4(turn):mul(current.orientation)
    next.orientation = orientation
    next.offset = facing.offset(current.last, lovr.math.newMat4(turn):mul(current.last):mul(current.offset))
  end
  return holdOf(next)
end

return hold
