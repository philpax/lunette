local schema = require '@lunette-plugin/schema'

local SCHEMA = schema.object {
  -- Whether the gizmo is hidden, so the selected panel shows only its frame and the inspector. The Transform section's
  -- toggle saves it.
  hidden = schema.default(schema.boolean())(false),
  -- Whether the handles follow the workspace frame's axes rather than the selected panel's own. The Transform
  -- section's toggle saves it.
  frameAxes = schema.default(schema.boolean())(false),
  -- The length of a translation arrow, as the angle in degrees that it subtends at the head, so the gizmo is as easy
  -- to point at near and far. Without a tracked head the length is measured at one metre. Headset trials tune it.
  size = schema.default(schema.number { positive = true, maximum = 30 })(6),
  -- Whether a tracked fingertip drags a handle it touches.
  touch = schema.default(schema.boolean())(true),
}

export type Config = schema.Input<typeof(SCHEMA)>
export type Settings = schema.Output<typeof(SCHEMA)>

return { schema = SCHEMA }
