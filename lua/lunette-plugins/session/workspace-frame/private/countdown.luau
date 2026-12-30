-- The countdown before a lying-down recenter, shown in front of the head wherever it looks, because the user turns from
-- the wrist menu to the view that the recenter takes.
local passState = require '@lunette-plugins/graphics/pass-state'

local countdown = {}

-- Seconds from the request to the sample of the head.
countdown.SECONDS = 3

-- Metres from the head to the text, and the text's height there.
local DISTANCE = 1
local SIZE = 0.05
local BACKING = { 0.08, 0.08, 0.1, 0.9 }
local INK = { 1, 1, 1, 1 }

-- The whole seconds left, as a countdown reads: three until two are left, and never less than one.
function countdown.left(remaining: number): number
  return math.max(math.ceil(remaining), 1)
end

-- Draws the seconds left over everything else in the scene, given the head's pose in runtime space.
function countdown.draw(pass: Pass, head: Mat4, remaining: number): ()
  passState.withRestore(pass, function(): ()
    pass:setShader()
    pass:setMaterial(nil)
    pass:setDepthTest()
    pass:setDepthWrite(false)
    pass:transform(head)
    pass:setColor(BACKING[1], BACKING[2], BACKING[3], BACKING[4])
    pass:plane(0, 0, -DISTANCE, SIZE * 10, SIZE * 4, 0, 0, 0, 0, 'fill', 1, 1)
    pass:setColor(INK[1], INK[2], INK[3], INK[4])
    pass:text('Look ahead to recenter', 0, SIZE, -DISTANCE, SIZE * 0.6, 0, 0, 1, 0, 0, 'center', 'middle')
    pass:text(
      tostring(countdown.left(remaining)),
      0,
      -SIZE * 0.5,
      -DISTANCE,
      SIZE * 1.6,
      0,
      0,
      1,
      0,
      0,
      'center',
      'middle'
    )
  end)
end

return countdown
