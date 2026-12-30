-- Draws a line of text in the scene for the user to read at a glance: at a constant angular size, on a backing in the
-- theme's raised colour, over everything else in the scene.
local theme = require '@lunette-contracts/theme'

local readout = {}

-- The angle in degrees that the text's height subtends at the head.
local SIZE = 1.2
-- The margin of the backing around the text, as a fraction of the text's height.
readout.MARGIN = 0.4

-- The height in metres of a line read from a distance.
function readout.height(distance: number): number
  return math.tan(math.rad(SIZE)) * math.max(distance, 0.1)
end

-- Draws the line at a transform that makes the text one unit tall. The caller saves and restores the pass's state.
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
  pass:plane(lovr.math.mat4(transform):scale(width + readout.MARGIN * 2, 1 + readout.MARGIN * 2, 1))
  pass:setColor(ink[1], ink[2], ink[3], ink[4] or 1)
  pass:text(text, lovr.math.mat4(transform):scale(1 / height), 0, 'center', 'middle')
end

return readout
