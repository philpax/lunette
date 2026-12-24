local schema = require '@lunette-plugin/schema'
local color = require '@lunette-contracts/schemas/color'

local POSITIVE = schema.number { positive = true }
local ANGLE = schema.number { minimum = 0, maximum = 45 }

local ALIGNMENT = schema.object {
  -- Whether alignment snapping applies. With it off, increment snapping still applies while its modifier is held.
  enabled = schema.default(schema.boolean())(true),
  -- The widest gap that a position snap pulls across, as the angle in degrees that the gap subtends at the head, so a
  -- snap reaches as far by eye near and far. Without a tracked head the gap is measured at one metre. Headset trials
  -- tune it.
  gap = schema.default(ANGLE)(0.5),
  -- The largest turn, in degrees, that an orientation snap pulls across. Headset trials tune it.
  turn = schema.default(ANGLE)(1),
  -- The fraction of each reach within which a snap holds the alignment exactly. Beyond it the pull eases to nothing,
  -- so a slow drag never jumps into or out of a snap. At one, a snap holds everywhere within reach.
  hold = schema.default(schema.number { minimum = 0, maximum = 1 })(0.5),
  -- How near another panel must be to align with, as the angle in degrees that the gap between the two subtends at the
  -- head. Its pull weakens over the outer half of that angle.
  near = schema.default(ANGLE)(8),
}

local INCREMENT = schema.object {
  -- The step, in metres, that movement from the start of the manipulation rounds to along each free direction.
  distance = schema.default(POSITIVE)(0.05),
  -- The step, in degrees, that each turn from the start of the manipulation rounds to.
  angle = schema.default(POSITIVE)(15),
  -- The step, in metres of width, that a change of scale from the start of the manipulation rounds to.
  scale = schema.default(POSITIVE)(0.05),
  -- The step, in units of content such as a window's logical pixels, that each dimension of a resize drag's content
  -- size rounds its change from the start of the manipulation to.
  content = schema.default(POSITIVE)(16),
}

local SCHEMA = schema.object {
  alignment = schema.default(ALIGNMENT)(ALIGNMENT.parse {}),
  increment = schema.default(INCREMENT)(INCREMENT.parse {}),
  -- The colour of the guides, or the theme's accent when unset.
  guideColor = schema.optional(color),
  -- The thickness of the guides, as the angle in degrees that it subtends at the head.
  guideWidth = schema.default(schema.number { positive = true, maximum = 5 })(0.1),
}

export type Config = schema.Input<typeof(SCHEMA)>
export type Settings = schema.Output<typeof(SCHEMA)>

return { schema = SCHEMA }
