-- The readout of a keyboard manipulation, which shows its state in the scene so that it is visible in a headset: one
-- line that names the operation, its constraint and whose axes it follows, and the typed value in brackets, or the
-- amount that the mouse has moved, turned, or scaled the target. It stands below the target as the viewer sees it,
-- faces the head, and keeps a constant angular size.
local theme = require '@lunette-contracts/theme'
local facing = require '@lunette-plugins/manipulation/facing'
local modal = require './modal'

local readout = {}

-- The angle in degrees that the text's height subtends at the head.
local SIZE = 1.2
-- The margin of the backing around the text, as a fraction of the text's height.
local MARGIN = 0.4

local VERBS: { [modal.Mode]: string } = { move = 'Move', rotate = 'Rotate', scale = 'Scale' }
local NAMES: { string } = { 'X', 'Y', 'Z' }
local PLANES: { string } = { 'YZ', 'XZ', 'XY' }
local OWNERS: { [modal.Axes]: string } = { target = 'panel', frame = 'workspace' }

-- The line that the readout shows for a manipulation's state and the amount of its latest proposal.
function readout.text(state: modal.State, amount: number): string
  local words = VERBS[state.mode]
  local constraint = state.constraint
  if constraint.kind == 'axis' then
    local preposition = if state.mode == 'rotate' then 'about' else 'along'
    words ..= ` {preposition} {NAMES[constraint.axis]} ({OWNERS[constraint.axes]})`
  elseif constraint.kind == 'plane' then
    words ..= ` in the {PLANES[constraint.axis]} plane ({OWNERS[constraint.axes]})`
  end
  local typed = modal.typing(state)
  local value = if typed then `[{modal.text(state)}]` else nil
  if state.mode == 'scale' then
    return `{words}: ×{value or string.format('%.3f', amount)}`
  elseif state.mode == 'rotate' then
    return `{words}: {value or string.format('%.1f', amount)}°`
  end
  return `{words}: {value or string.format('%.3f', amount)} m`
end

-- The transform of the readout's text, one unit tall, centred below a target with the pose and size in metres as the
-- viewer at `head` sees it, clear of the target's lowest corner, facing the head. Without a tracked head, or with the
-- head along the up from the target, it stands below the target's own lower edge and faces as the target does.
function readout.place(pose: Mat4, width: number, height: number, head: vector?, up: vector): Mat4
  local position = facing.position(pose)
  local orientation = facing.orientation(pose)
  local rx, ry, rz = orientation:mul(1, 0, 0, 0)
  local ux, uy, uz = orientation:mul(0, 1, 0, 0)
  local right, own = vector.pack(rx, ry, rz), vector.pack(ux, uy, uz)
  local distance = if head then vector.magnitude(position - head) else 1
  local size = math.tan(math.rad(SIZE)) * math.max(distance, 0.1)
  -- The up as the viewer sees it, across the line of sight.
  local lift, seen = own, false
  if head and distance > 1e-6 then
    local sight = (position - head) / distance
    local across = up - sight * vector.dot(up, sight)
    if vector.magnitude(across) > 0.1 then
      lift, seen = vector.normalize(across), true
    end
  end
  local extent = math.abs(vector.dot(right, lift)) * width / 2 + math.abs(vector.dot(own, lift)) * height / 2
  local anchor = position - lift * (extent + size * (1 + MARGIN))
  local turned = if head and seen then facing.toward(anchor, head, up, orientation) else nil
  return facing.place(anchor, turned or orientation, vector.pack(size, size, size))
end

-- Draws the line at the transform, on a backing in the theme's raised colour, over everything else in the scene. The
-- caller has set the pass to the workspace frame and saves and restores its state.
function readout.draw(pass: Pass, transform: Mat4, text: string, colors: theme.Colors, font: Font): ()
  local height = font:getHeight()
  local width = font:getWidth(text) / height
  local back, ink = colors.raised, colors.ink
  pass:setShader()
  pass:setMaterial(nil)
  pass:setDepthTest()
  pass:setDepthWrite(false)
  pass:setFont(font)
  pass:setColor(back[1], back[2], back[3], back[4] or 1)
  pass:plane(lovr.math.mat4(transform):scale(width + MARGIN * 2, 1 + MARGIN * 2, 1))
  pass:setColor(ink[1], ink[2], ink[3], ink[4] or 1)
  pass:text(text, lovr.math.mat4(transform):scale(1 / height), 0, 'center', 'middle')
end

return readout
