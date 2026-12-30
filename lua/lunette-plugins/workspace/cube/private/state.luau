-- The state of the open switcher, which its parts share, and the conversions between runtime space and the switcher's
-- own space. The switcher makes a new state each time it opens.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local workspaces = require '@lunette-contracts/workspaces'
local contents = require './contents'
local depth = require './depth'
local drag = require './drag'
local touch = require './touch'
local volume = require './volume'

local state = {}

-- A pointer's held press that drags the cursor, with the session that follows it.
export type PointerPress = {
  read kind: 'pointer',
  read drag: drag.Drag,
  read pointer: interaction.Pointer,
  read holding: 'grip' | 'primary',
  control: interaction.SessionControl?,
}
export type Press = PointerPress | { read kind: 'fingertip', read drag: drag.Drag, read hand: touch.Hand }

export type Open = {
  -- The session that holds key routing, which a mouse that drags joins, because a mouse always drives a session with it.
  control: interaction.SessionControl?,
  -- From the switcher's space to runtime space, and back.
  read toRuntime: Mat4,
  read toLocal: Mat4,
  cursor: vector,
  focus: vector,
  eye: vector,
  read tiles: { volume.Tile },
  contents: contents.Contents,
  -- Seconds since the contents were built, or nil once something in them changed.
  age: number?,
  -- The cell that each pointer hovers.
  read hovered: { [interaction.Pointer]: vector },
  -- The panels that a choice sends to the chosen workspace, or nil when a choice switches to it.
  read sending: workspaces.PanelList?,
  press: Press?,
  read depth: depth.Depth,
  -- Withholds fingertips from what stands behind the volume.
  suppression: plugin.Effect?,
}

-- `toRuntime` places the switcher in runtime space, and `eye` is where the user's eye is in the switcher's.
function state.new(cell: vector, toRuntime: Mat4, eye: vector, sending: workspaces.PanelList?): Open
  return {
    control = nil,
    toRuntime = toRuntime,
    toLocal = lovr.math.newMat4(toRuntime):invert(),
    cursor = cell,
    focus = cell,
    eye = eye,
    tiles = {},
    contents = {},
    age = nil,
    hovered = {},
    sending = sending,
    press = nil,
    depth = depth.new(),
    suppression = nil,
  }
end

function state.point(open: Open, point: vector): vector
  local x, y, z = open.toLocal:mul(point.x, point.y, point.z, 1)
  return vector.pack(x, y, z)
end

-- A runtime-space ray in the switcher's space, with a unit direction.
function state.ray(open: Open, origin: vector, direction: vector): (vector, vector)
  local x, y, z = open.toLocal:mul(direction.x, direction.y, direction.z, 0)
  return state.point(open, origin), vector.normalize(vector.pack(x, y, z))
end

return state
