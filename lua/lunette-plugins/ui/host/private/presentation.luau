-- Places panels whose presentation the host controls: dialogs in front of their parent, or of the head, follow
-- panels lazily ahead of the head, and world panels made without a pose ahead of the head, or where their options say,
-- when they first show.

local uiHost = require '@lunette-contracts/ui-host'
local vocabulary = require '@lunette-contracts/vocabulary'
local workspaceFrame = require '@lunette-contracts/workspace-frame'
local curved = require '@lunette-plugins/graphics/curved-surface'
local records = require './records'
local motion = require './motion'

local presentation = {}

-- A follow panel sits this far ahead of the head and this far below eye level.
local FOLLOW_DISTANCE = 0.65
local FOLLOW_DROP = 0.18
-- It moves to a new target only when the head turns this far from the current one, so it does not swim.
local FOLLOW_THRESHOLD = math.rad(25)
local FOLLOW_RATE = 6
-- A panel opens no nearer to the head than this, unless its owner says so, and otherwise at this share of the distance to
-- what stands before its place, so that nothing covers it.
local NEAREST, BEFORE = 0.6, 0.9
-- Metres below eye level at which a panel opens that does not say where.
local DROP = 0.05
-- A target that scales with its attachment leaves the attachment's layout width alone but for rounding, which would
-- otherwise lay it out again on every frame.
local WIDTH_ROUNDING = 1e-6

export type Head = { position: vector, forward: vector }

-- The head's position and its forward direction levelled in the workspace frame, both in the frame, or nil when the
-- head is untracked. Panels are posed in the frame, so they open level with its horizontal plane.
function presentation.head(frame: Mat4): Head?
  local headset = lovr.headset
  if not headset or not headset.getPosition then
    return nil
  end
  local position = workspaceFrame.pointToFrame(frame, vector.pack(headset.getPosition 'head'))
  local forward = workspaceFrame.directionToFrame(frame, vector.pack(headset.getDirection 'head'))
  local length = math.sqrt(forward.x * forward.x + forward.z * forward.z)
  if length < 1e-6 then
    return nil
  end
  return { position = position, forward = vector.pack(forward.x / length, 0, forward.z / length) }
end

-- A pose at the point, facing the head.
local function facing(point: vector, head: vector): Mat4
  local toward = vector.pack(head.x - point.x, 0, head.z - point.z)
  local angle = math.atan2(toward.x, toward.z)
  return lovr.math.mat4():translate(point.x, point.y, point.z):rotate(angle, 0, 1, 0)
end

-- A pose at the point whose front points at the head from any height.
local function leaning(point: vector, head: vector): Mat4
  local level = vector.magnitude(vector.pack(head.x - point.x, 0, head.z - point.z))
  return facing(point, head):rotate(-math.atan2(head.y - point.y, level), 1, 0, 0)
end

-- How far ahead of the head a panel opens: the distance asked for, or nearer where another surface stands before that on
-- the level line of sight. The ray is in runtime space. A surface nearer than any panel opens, such as a menu on a raised
-- wrist, does not count.
function presentation.opening(
  offered: { read [number]: vocabulary.Surface },
  own: vocabulary.Surface?,
  origin: vector,
  direction: vector,
  distance: number
): number
  local clear = distance
  for _, surface in offered do
    if surface ~= own and not surface.dead then
      local _, _, at = surface:raycast(origin, direction)
      if at and at > NEAREST and at * BEFORE < clear then
        clear = at * BEFORE
      end
    end
  end
  return math.max(clear, math.min(distance, NEAREST))
end

local function ahead(head: Head, distance: number, drop: number): vector
  local point = head.position + head.forward * distance
  return vector.pack(point.x, point.y - drop, point.z)
end

-- Writes where the panel hangs from a target at a pose: tangent to the target's bottom edge, including when it is curved.
function presentation.hang(
  record: records.Panel,
  target: vocabulary.Surface,
  pose: Mat4,
  theme: uiHost.Theme,
  into: Mat4
): ()
  local width, height = target.width or 0, target.height or 0
  local surface = curved.kept(record.targetShape, width, height, target.curve or 0, target.curveAxis or 0)
  local held = if surface == record.targetShape then record.targetEdge else nil
  local edge = held or curved.frame(surface, width / 2, height, 0)
  record.targetShape, record.targetEdge = surface, edge
  local below = record.gap + record.height * record.scale / 2
  into:set(pose):mul(edge):translate(0, -below, theme.elevation.contentOffset)
end

function presentation.attach(record: records.Panel, theme: uiHost.Theme): boolean
  local target = record.target
  local pose = if target then target.pose else nil
  if not target or target.dead or target.hidden or not pose then
    return false
  end
  presentation.hang(record, target, pose, theme, record.pose)
  return true
end

-- Advances one panel's presentation by a frame.
function presentation.place(
  record: records.Panel,
  head: Head?,
  dt: number,
  theme: uiHost.Theme,
  opening: (records.Panel, Head) -> number
): ()
  if record.presentation == 'attach' then
    if not presentation.attach(record, theme) then
      return
    end
    local target = record.target
    local width = if target and target.width then target.width / record.scale else nil
    if width and math.abs(width - (record.minWidth or 0)) > WIDTH_ROUNDING then
      record.minWidth = width
    end
  elseif record.presentation == 'world' then
    -- A world panel made without a pose opens ahead of the head, as a dialog without a parent does, and then stays
    -- where it opened until it is moved.
    if record.placeAhead and motion.drawn(record) and head then
      record.placeAhead = nil
      local opens = if record.options then record.options.opens else nil
      record.pose:set(
        if opens
          then leaning(ahead(head, opens.distance, opens.drop), head.position):translate(opens.side or 0, 0, 0)
          else facing(ahead(head, opening(record, head), DROP), head.position)
      )
    end
  elseif record.presentation == 'dialog' then
    local parent = record.parent
    if parent and not parent.dead then
      record.pose:set(parent.pose):translate(0, 0, theme.elevation.dialog)
    elseif record.followTarget == nil and head then
      -- A dialog without a parent opens ahead of the head and then stays where it opened.
      local target = facing(ahead(head, opening(record, head), DROP), head.position)
      record.followTarget = lovr.math.newMat4(target)
      record.pose:set(target)
    end
  elseif record.presentation == 'follow' and head then
    local wanted = ahead(head, FOLLOW_DISTANCE, FOLLOW_DROP)
    local target = record.followTarget
    if target == nil then
      record.followTarget = lovr.math.newMat4(facing(wanted, head.position))
      record.pose:set(record.followTarget :: Mat4)
      return
    end
    local tx, ty, tz = target:getPosition()
    local current = vector.pack(tx, ty, tz) - head.position
    local desired = wanted - head.position
    local cosine = vector.dot(vector.normalize(vector.pack(current.x, 0, current.z)), head.forward)
    if
      math.acos(math.clamp(cosine, -1, 1)) > FOLLOW_THRESHOLD
      or math.abs(vector.magnitude(current) - vector.magnitude(desired)) > 0.3
    then
      target:set(facing(wanted, head.position))
    end
    local blend = 1 - math.exp(-dt * FOLLOW_RATE)
    local px, py, pz = record.pose:getPosition()
    local x, y, z = px + (tx - px) * blend, py + (ty - py) * blend, pz + (tz - pz) * blend
    record.pose:set(facing(vector.pack(x, y, z), head.position))
  end
end

-- The panel that a chain of overlays opened from, or the panel itself when it is not an overlay.
function presentation.owner(panel: records.Panel): records.Panel
  local owner = panel
  while owner.overlay do
    owner = owner.overlay.opener
  end
  return owner
end

-- Whether presses on a panel are blocked by an open modal dialog.
function presentation.blocked(panel: records.Panel, panels: { records.Panel }): boolean
  local owner = presentation.owner(panel)
  if owner.inputMethod then
    return false
  end
  for _, other in panels do
    if other.presentation == 'dialog' and motion.shown(other) and other ~= owner then
      if other.modality == 'session' or other.parent == owner then
        return true
      end
    end
  end
  return false
end

return presentation
