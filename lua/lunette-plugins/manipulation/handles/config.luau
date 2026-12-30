local schema = require '@lunette-plugin/schema'
local color = require '@lunette-contracts/schemas/color'

local SCHEMA = schema.object {
  -- The thickness of the frame around a panel, as the angle in degrees that it subtends at the head, so a handle is as
  -- easy to point at near and far. Without a tracked head the thickness is measured at one metre. The scale handle's
  -- diameter is a little larger, and it takes hits within the sphere it draws. Headset trials tune it.
  thickness = schema.default(schema.number { positive = true, maximum = 10 })(1),
  -- The colour of the frame, or the theme's muted ink when unset.
  color = schema.optional(color),
  -- The colour of the handle under a pointer or being dragged, and of a frame that the keys go to because the mouse
  -- cursor is on it, or the theme's accent when unset.
  activeColor = schema.optional(color),
  -- The colour of the outline of the panel that keys go to, or the theme's ink when unset.
  focusColor = schema.optional(color),
}

export type Config = schema.Input<typeof(SCHEMA)>
export type Settings = schema.Output<typeof(SCHEMA)>

return { schema = SCHEMA }
