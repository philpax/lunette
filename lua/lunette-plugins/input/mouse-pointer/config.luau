local schema = require '@lunette-plugin/schema'
local color = require '@lunette-contracts/schemas/color'

local positive = schema.number { positive = true }
local nonnegative = schema.number { minimum = 0 }
local policy = schema.enum<<'requested' | 'lunette'>> { 'requested', 'lunette' }

local speed = schema.refine(schema.object {
  -- Radians per count of a slow mouse and of a fast one. Equal values turn acceleration off.
  slow = schema.default(positive)(0.0003),
  fast = schema.default(positive)(0.002),
  -- Counts per second up to which a mouse is slow, and from which it is fast. The speed rises evenly between them.
  slowBelow = schema.default(positive)(200),
  fastAbove = schema.default(positive)(4000),
})(function(value: { read slowBelow: number, read fastAbove: number }): ()
  if value.fastAbove <= value.slowBelow then
    error('fastAbove is not greater than slowBelow', 0)
  end
end)

local descriptor = schema.object {
  -- Drives the pointer from the desktop window in a headset session too. Off by default, because the desktop window's
  -- mouse input then reaches the scene whenever the window is used. Host input capture drives the pointer either way.
  headset = schema.default(schema.boolean())(false),
  -- How far the cursor turns about the head, on panels and off them. Capture delivers the mouse's own counts, without
  -- the host's pointer acceleration, so the cursor has its own.
  speed = schema.default(speed)(speed.parse {}),
  -- The fraction of the cursor's speed that remains while the precision modifier is held during a manipulation that
  -- the mouse drives.
  precision = schema.default(schema.number { positive = true, maximum = 1 })(0.25),
  -- Logical pixels that one wheel unit scrolls.
  scrollScale = schema.default(nonnegative)(15),
  -- How far one wheel unit pushes a grabbed panel, or the cursor while it carries a drag payload, away or pulls it
  -- nearer, as the exponent of the factor by which its distance changes.
  pushScale = schema.default(nonnegative)(0.1),
  -- Metres from the head where the cursor sits before it has been on a panel.
  distance = schema.default(positive)(1.5),
  -- The cursor's angular radius in radians, so the cursor keeps its apparent size at any distance.
  cursorAngle = schema.default(positive)(0.004),
  -- The angular width in radians of the outline around the cursor. Zero draws no outline.
  outlineAngle = schema.default(nonnegative)(0.0015),
  -- Which cursor shows over a window panel and over a monitor mirror: the cursor that the target requests, or the
  -- lunette cursor. A toolkit panel requests no cursor, so it always shows the lunette cursor.
  windowCursor = schema.default(policy) 'requested',
  mirrorCursor = schema.default(policy) 'requested',
  -- Seconds without mouse input after which a headset session hides the cursor and its hover, so it does not hover
  -- whatever lies under it; the next mouse input shows it where it was. The desktop simulator keeps it, and so do a
  -- manipulation that the mouse drives, a held button, and a carried drag payload, however long the mouse is still.
  idleTimeout = schema.default(positive)(3),
  -- The colours default to the toolkit theme's muted ink, its accent, and its surface.
  color = schema.optional(color),
  hoverColor = schema.optional(color),
  outlineColor = schema.optional(color),
}

export type Config = schema.Input<typeof(descriptor)>
export type Settings = schema.Output<typeof(descriptor)>

return { schema = descriptor }
