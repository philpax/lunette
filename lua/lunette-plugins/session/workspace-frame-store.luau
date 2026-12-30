-- Reads and writes the workspace frame's store, version 1 of `workspace-frame.saved`. The workspace frame provider
-- writes it, and a plugin that follows the frame reads it as the last persisted frame while no provider runs. The file
-- holds the frame's position and its orientation as a unit quaternion, so every frame it holds is rigid, and the eye
-- height that lying-down recenters use.

local versionedFile = require '@lunette-plugins/storage/versioned-file'

local store = {}

-- What the store holds: the frame, and the head's height above the floor at the most recent gravity-aligned recenter.
export type Stored = { read frame: Mat4, read eyeHeight: number }

export type Loaded =
  { read kind: 'missing' }
  | { read kind: 'frame', read frame: Mat4, read eyeHeight: number }
  | { read kind: 'fromTheFuture', read found: number }
  | { read kind: 'broken', read message: string }

store.FILE = 'workspace-frame.saved'
store.VERSION = 1
-- The eye height before any gravity-aligned recenter has measured one.
store.EYE_HEIGHT = 1.5

local function finite(value: unknown): boolean
  return type(value) == 'number' and value == value and math.abs(value) < math.huge
end

-- The unit quaternion of a rigid matrix's rotation, computed in double precision from its columns, so a frame near the
-- identity keeps its small angle. A float angle and axis would not.
local function quaternion(frame: Mat4): (number, number, number, number)
  local m = { frame:unpack(true) }
  local r00, r10, r20 = m[1], m[2], m[3]
  local r01, r11, r21 = m[5], m[6], m[7]
  local r02, r12, r22 = m[9], m[10], m[11]
  local trace = r00 + r11 + r22
  local x, y, z, w
  if trace > 0 then
    local s = math.sqrt(trace + 1) * 2
    w, x, y, z = s / 4, (r21 - r12) / s, (r02 - r20) / s, (r10 - r01) / s
  elseif r00 > r11 and r00 > r22 then
    local s = math.sqrt(1 + r00 - r11 - r22) * 2
    w, x, y, z = (r21 - r12) / s, s / 4, (r01 + r10) / s, (r02 + r20) / s
  elseif r11 > r22 then
    local s = math.sqrt(1 + r11 - r00 - r22) * 2
    w, x, y, z = (r02 - r20) / s, (r01 + r10) / s, s / 4, (r12 + r21) / s
  else
    local s = math.sqrt(1 + r22 - r00 - r11) * 2
    w, x, y, z = (r10 - r01) / s, (r02 + r20) / s, (r12 + r21) / s, s / 4
  end
  local length = math.sqrt(x * x + y * y + z * z + w * w)
  return x / length, y / length, z / length, w / length
end

-- The stored value that a file's data holds, or nil and the reason it holds none.
function store.decode(data: { [string]: any }): (Stored?, string?)
  local position, orientation, eyeHeight = data.position, data.orientation, data.eyeHeight
  if type(position) ~= 'vector' then
    return nil, 'the frame has no position'
  end
  if type(orientation) ~= 'table' or #orientation ~= 4 then
    return nil, 'the frame has no orientation of four quaternion components'
  end
  for index = 1, 4 do
    if not finite(orientation[index]) then
      return nil, 'the frame has an orientation component that is not a finite number'
    end
  end
  if not finite(eyeHeight) or eyeHeight <= 0 then
    return nil, 'the frame has no positive eye height'
  end
  local x, y, z, w = orientation[1], orientation[2], orientation[3], orientation[4]
  local length = math.sqrt(x * x + y * y + z * z + w * w)
  if length < 1e-6 then
    return nil, 'the frame has an orientation that is not a rotation'
  end
  x, y, z, w = x / length, y / length, z / length, w / length
  local sine = math.sqrt(x * x + y * y + z * z)
  local frame = lovr.math.newMat4():translate(position)
  if sine > 0 then
    frame:rotate(2 * math.atan2(sine, w), x / sine, y / sine, z / sine)
  end
  return { frame = frame, eyeHeight = eyeHeight }, nil
end

function store.encode(frame: Mat4, eyeHeight: number): { [string]: any }
  local px, py, pz = frame:getPosition()
  local x, y, z, w = quaternion(frame)
  return { position = vector.create(px, py, pz), orientation = { x, y, z, w }, eyeHeight = eyeHeight }
end

-- The value that reading back what `encode` writes gives, so a writer can hold exactly what a reader will.
function store.stored(frame: Mat4, eyeHeight: number): Stored
  return assert(store.decode(store.encode(frame, eyeHeight)))
end

function store.read(): Loaded
  local loaded = versionedFile.read(store.FILE, store.VERSION)
  if loaded.kind == 'missing' then
    return { kind = 'missing' }
  elseif loaded.kind == 'fromTheFuture' then
    return { kind = 'fromTheFuture', found = loaded.found }
  elseif loaded.kind == 'broken' then
    return { kind = 'broken', message = loaded.message }
  end
  local stored, reason = store.decode(loaded.data)
  if not stored then
    return { kind = 'broken', message = reason :: string }
  end
  return { kind = 'frame', frame = stored.frame, eyeHeight = stored.eyeHeight }
end

-- Replaces the file atomically, raising if the write fails.
function store.write(frame: Mat4, eyeHeight: number): ()
  versionedFile.write(store.FILE, store.VERSION, store.encode(frame, eyeHeight))
end

return store
