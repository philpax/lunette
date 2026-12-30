local schema = require '@lunette-plugin/schema'

local SCHEMA = schema.object {
  -- The largest distance, in metres, from the interactor to the point it grabs at which a target is within reach. A
  -- grab decides reach once, at its start. Headset trials tune it.
  reachThreshold = schema.default(schema.number { minimum = 0 })(0.6),
  -- How fast, in radians per second, the yaw axis turns a held target at full deflection.
  yawSpeed = schema.default(schema.number { minimum = 0 })(2),
  -- How many radians a mouse rotate drag turns a panel for each radian the cursor turns.
  rotateGain = schema.default(schema.number { minimum = 0 })(2),
  -- How many radians a turn in place turns a panel for each count that the mouse reports.
  turnGain = schema.default(schema.number { minimum = 0 })(0.003),
  -- The step, in degrees, that a turn in place rounds the panel's angles to while Shift is held.
  turnStep = schema.default(schema.number { positive = true, maximum = 180 })(45),
  -- The scale step of one wheel notch: the width grows by a factor of e to this power.
  scaleStep = schema.default(schema.number { minimum = 0 })(0.1),
}

export type Config = schema.Input<typeof(SCHEMA)>
export type Settings = schema.Output<typeof(SCHEMA)>

return { schema = SCHEMA }
