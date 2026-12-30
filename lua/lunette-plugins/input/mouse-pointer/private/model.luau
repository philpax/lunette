-- The world-locked cursor: a point that the ray from the head passes through. On a panel the point is held in the
-- panel's pixel coordinates, so it moves with the panel. Off panels it is held as a direction in the workspace frame at
-- a depth. Mouse motion turns the cursor by the same angle in both. A motion that crosses a panel's edge leaves the
-- panel at the edge and turns by the rest of the motion, so the point is continuous.
-- Each frame the cursor re-anchors to the first surface its ray hits. docs/development/ui/manipulation.md#cursor
-- specifies the model.
local vocabulary = require '@lunette-contracts/vocabulary'
local projection = require '@lunette-plugins/manipulation/cursor-projection'

local model = {}

export type Surface = vocabulary.Surface

export type Anchor =
  { read kind: 'panel', read surface: Surface, read x: number, read y: number }
  | { read kind: 'space', read direction: projection.Direction }

export type Cursor = {
  anchor: Anchor,
  -- Metres from the head to the point: the depth of the panel the cursor last left, while it is off panels.
  depth: number,
  -- The point where the cursor last was, which holds it when its panel goes.
  last: vector?,
}

-- What the cursor reads of the scene this frame.
export type Scene = {
  read head: vector,
  read frame: Mat4,
  -- The panel geometry of a surface the cursor can hold a pixel on, or nil.
  read panel: (Surface) -> projection.Panel?,
}

-- How far the cursor turns: radians per count of a slow mouse and of a fast one, and the counts per second between
-- which the one gives way to the other.
export type Speed = {
  read slow: number,
  read fast: number,
  read slowBelow: number,
  read fastAbove: number,
}

-- The nearest a cursor's point comes to the head.
model.NEAREST = 0.05
-- The least time in seconds that a motion is taken to last.
local SHORTEST = 0.001
-- The pixels over which the angular size of a panel's pixel is measured.
local SPAN = 8
-- The least angular size of a pixel, as a fraction of its size face on, so the cursor does not run away along a panel
-- that is seen edge-on.
local GRAZING = 0.25

-- A cursor ahead along a direction in the workspace frame, at a depth.
function model.new(direction: projection.Direction, depth: number): Cursor
  return { anchor = { kind = 'space', direction = direction }, depth = math.max(depth, model.NEAREST), last = nil }
end

local function live(surface: Surface): boolean
  return not surface.dead and not surface.hidden
end

-- The panel an anchor holds its pixel on, or nil when the panel is gone.
local function panelOf(anchor: Anchor, scene: Scene): projection.Panel?
  if anchor.kind ~= 'panel' or not live(anchor.surface) then
    return nil
  end
  return scene.panel(anchor.surface)
end

-- Holds the cursor as the direction from the head to a point, at that point's depth.
local function holdAt(cursor: Cursor, scene: Scene, point: vector): ()
  local outward = point - scene.head
  local distance = vector.magnitude(outward)
  if distance < 1e-9 then
    return
  end
  cursor.anchor = { kind = 'space', direction = projection.fromRuntime(scene.frame, outward) }
  cursor.depth = math.max(distance, model.NEAREST)
  cursor.last = point
end

-- The cursor's point in runtime space. A cursor whose panel has gone stays where it last was, off panels.
function model.point(cursor: Cursor, scene: Scene): vector
  local anchor = cursor.anchor
  if anchor.kind == 'panel' then
    local panel = panelOf(anchor, scene)
    if panel then
      local point = projection.pointOf(panel, anchor.x, anchor.y)
      cursor.last = point
      return point
    end
    local last = cursor.last
    if last then
      holdAt(cursor, scene, last)
    end
    if cursor.anchor.kind == 'panel' then
      cursor.anchor = { kind = 'space', direction = { yaw = 0, pitch = 0 } }
    end
  end
  local held = cursor.anchor
  assert(held.kind == 'space', 'mouse pointer: the cursor is off panels here')
  local point = scene.head + projection.toRuntime(scene.frame, held.direction) * cursor.depth
  cursor.last = point
  return point
end

-- Holds the cursor as a direction where it is now, as it is held off panels. A session that the mouse drives moves its
-- target with the cursor, so the cursor stops following the target's pixels.
function model.detach(cursor: Cursor, scene: Scene): ()
  if cursor.anchor.kind == 'panel' then
    holdAt(cursor, scene, model.point(cursor, scene))
  end
end

-- Radians per count for a motion of some counts over a time in seconds.
function model.gain(speed: Speed, dx: number, dy: number, seconds: number): number
  local rate = math.sqrt(dx * dx + dy * dy) / math.max(seconds, SHORTEST)
  local along = math.clamp((rate - speed.slowBelow) / (speed.fastAbove - speed.slowBelow), 0, 1)
  return speed.slow + (speed.fast - speed.slow) * along
end

-- The pixels that a turn of one radian passes at a pixel of a panel, along the panel's x and its y.
local function pixelsPerRadian(panel: projection.Panel, head: vector, x: number, y: number): (number, number)
  local outward = projection.pointOf(panel, x, y) - head
  local distance = math.max(vector.magnitude(outward), model.NEAREST)
  local function along(point: vector): number
    local other = point - head
    local across = vector.magnitude(vector.cross(outward, other))
    local angle = across / (distance * math.max(vector.magnitude(other), model.NEAREST)) / SPAN
    return 1 / math.max(angle, panel.pixel / distance * GRAZING)
  end
  return along(projection.pointOf(panel, x + SPAN, y)), along(projection.pointOf(panel, x, y + SPAN))
end

-- Moves the cursor by a turn in radians, with x rightward and y downward. On a panel the turn moves the pixel, along
-- the panel's own axes; the part beyond the panel's edge turns the cursor from the edge.
function model.move(cursor: Cursor, dx: number, dy: number, scene: Scene): ()
  if dx == 0 and dy == 0 then
    return
  end
  local anchor = cursor.anchor
  if anchor.kind == 'panel' then
    local panel = panelOf(anchor, scene)
    if not panel then
      model.detach(cursor, scene)
    else
      local across, down = pixelsPerRadian(panel, scene.head, anchor.x, anchor.y)
      local px, py = dx * across, dy * down
      local staying = projection.exit(panel, anchor.x, anchor.y, px, py)
      if staying >= 1 then
        cursor.anchor = { kind = 'panel', surface = anchor.surface, x = anchor.x + px, y = anchor.y + py }
        return
      end
      holdAt(cursor, scene, projection.pointOf(panel, anchor.x + px * staying, anchor.y + py * staying))
      dx, dy = dx * (1 - staying), dy * (1 - staying)
    end
  end
  local held = cursor.anchor
  if held.kind == 'space' then
    cursor.anchor = {
      kind = 'space',
      direction = projection.turn(held.direction, dx, -dy),
    }
  end
end

-- Re-anchors the cursor to the first surface its ray hits: the hit surface and its distance along the ray, or nil when
-- the ray hits nothing. A cursor that stays on its panel keeps its pixel. A surface without panel geometry holds the
-- cursor off panels at the hit's depth.
function model.reanchor(cursor: Cursor, scene: Scene, direction: vector, hit: Surface?, distance: number?): ()
  local anchor = cursor.anchor
  if not hit or not distance then
    model.detach(cursor, scene)
    return
  end
  if anchor.kind == 'panel' and anchor.surface == hit then
    return
  end
  local point = scene.head + direction * distance
  local panel = scene.panel(hit)
  if panel then
    local x, y = projection.pixelOf(panel, point)
    cursor.anchor = { kind = 'panel', surface = hit, x = x, y = y }
    cursor.depth = math.max(distance, model.NEAREST)
    cursor.last = point
  else
    holdAt(cursor, scene, point)
  end
end

-- Moves where the cursor's ray starts from one scene's head to another's, and keeps the cursor's point where it is.
function model.reseat(cursor: Cursor, from: Scene, to: Scene): ()
  holdAt(cursor, to, model.point(cursor, from))
end

-- The live surface that the cursor is held on, or nil off panels.
function model.surface(cursor: Cursor): Surface?
  local anchor = cursor.anchor
  if anchor.kind == 'panel' and live(anchor.surface) then
    return anchor.surface
  end
  return nil
end

-- Moves the cursor to a direction in runtime space, off panels at its depth, as the recenter binding and the desktop
-- simulator's window cursor do. The next re-anchor finds the surface there.
function model.aim(cursor: Cursor, scene: Scene, direction: vector): ()
  if cursor.anchor.kind == 'panel' then
    model.detach(cursor, scene)
  end
  cursor.anchor = { kind = 'space', direction = projection.fromRuntime(scene.frame, direction) }
end

-- Sets the depth of a cursor held off panels.
function model.setDepth(cursor: Cursor, depth: number): ()
  cursor.depth = math.max(depth, model.NEAREST)
end

-- A copy of the cursor, which relative mouse mode restores when it ends.
function model.copy(cursor: Cursor): Cursor
  return { anchor = cursor.anchor, depth = cursor.depth, last = cursor.last }
end

return model
