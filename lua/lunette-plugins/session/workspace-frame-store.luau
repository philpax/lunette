-- Reads and writes the workspace frame's store, version 1 of `workspace-frame.saved`. The workspace frame provider
-- writes it, and a plugin that follows the frame reads it as the last persisted frame while no provider runs. The file
-- holds the frame's position and its rotation as an angle about an axis, so every frame it holds is rigid.

local versionedFile = require '@lunette-plugins/storage/versioned-file'

local store = {}

export type Loaded =
  { read kind: 'missing' }
  | { read kind: 'frame', read frame: Mat4 }
  | { read kind: 'fromTheFuture', read found: number }
  | { read kind: 'broken', read message: string }

store.FILE = 'workspace-frame.saved'
store.VERSION = 1

local function finite(value: unknown): boolean
  return type(value) == 'number' and value == value and math.abs(value) < math.huge
end

-- The frame that a file's data holds, or nil and the reason it holds none.
function store.decode(data: { [string]: any }): (Mat4?, string?)
  local position, rotation = data.position, data.rotation
  if type(position) ~= 'vector' then
    return nil, 'the frame has no position'
  end
  if type(rotation) ~= 'table' or #rotation ~= 4 then
    return nil, 'the frame has no rotation of an angle and an axis'
  end
  for index = 1, 4 do
    if not finite(rotation[index]) then
      return nil, 'the frame has a rotation component that is not a finite number'
    end
  end
  local angle, ax, ay, az = rotation[1], rotation[2], rotation[3], rotation[4]
  -- An identity rotation reports a zero axis; any other zero axis names no rotation.
  if ax * ax + ay * ay + az * az < 1e-12 and math.abs(math.sin(angle / 2)) > 1e-6 then
    return nil, 'the frame turns about no axis'
  end
  return lovr.math.newMat4():translate(position):rotate(angle, ax, ay, az), nil
end

function store.encode(frame: Mat4): { [string]: any }
  local x, y, z, angle, ax, ay, az = frame:getPose()
  return { position = vector.create(x, y, z), rotation = { angle, ax, ay, az } }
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
  local frame, reason = store.decode(loaded.data)
  if not frame then
    return { kind = 'broken', message = reason :: string }
  end
  return { kind = 'frame', frame = frame }
end

-- Replaces the file atomically, raising if the write fails.
function store.write(frame: Mat4): ()
  versionedFile.write(store.FILE, store.VERSION, store.encode(frame))
end

return store
