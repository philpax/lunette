-- Panels, subspaces, and readings that the alignment tests share.
local alignment = require '@lunette-plugins/manipulation/alignment'
local facing = require '@lunette-plugins/manipulation/facing'

local panels = {}

panels.X, panels.Y, panels.Z = vector.pack(1, 0, 0), vector.pack(0, 1, 0), vector.pack(0, 0, 1)
panels.FREE = table.freeze {
  translation = { panels.X, panels.Y, panels.Z },
  rotation = { panels.X, panels.Y, panels.Z },
} :: alignment.Subspace
-- Snaps that hold everywhere within reach, among panels at any distance, so a case states where a snap lands alone.
panels.TUNING = table.freeze { distance = 0.03, angle = math.rad(3), hold = 1, near = 100 } :: alignment.Tuning

-- A flat panel a metre wide and half a metre high, at a position, turned by a yaw, a pitch, and a roll.
function panels.panel(
  x: number,
  y: number,
  z: number,
  yaw: number?,
  pitch: number?,
  roll: number?,
  width: number?
): alignment.Panel
  return {
    pose = lovr.math.newMat4():translate(x, y, z):mul(facing.fromAngles(yaw or 0, pitch or 0, roll or 0)),
    width = width or 1,
    height = 0.5,
    curve = 0,
    curveAxis = 0,
  }
end

-- A flat panel a metre wide and half a metre high at a pose.
function panels.at(pose: Mat4): alignment.Panel
  return { pose = pose, width = 1, height = 0.5, curve = 0, curveAxis = 0 }
end

-- A curved panel a metre wide and half a metre high, bent about its vertical.
function panels.curved(pose: Mat4, curve: number, curveAxis: number?): alignment.Panel
  return { pose = pose, width = 1, height = 0.5, curve = curve, curveAxis = curveAxis or 0 }
end

function panels.position(pose: Mat4): vector
  return facing.position(pose)
end

function panels.angles(pose: Mat4): (number, number, number)
  return facing.angles(facing.orientation(pose))
end

-- The guide kinds present.
function panels.kinds(guides: { alignment.Guide }): { [alignment.GuideKind]: number }
  local found: { [alignment.GuideKind]: number } = {}
  for _, guide in guides do
    found[guide.kind] = (found[guide.kind] or 0) + 1
  end
  return found
end

return table.freeze(panels)
