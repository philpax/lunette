local schema = require '@lunette-plugin/schema'
local color = require '@lunette-contracts/schemas/color'

local positive = schema.number { positive = true }
local nonnegative = schema.number { minimum = 0 }
local policy = schema.enum<<'requested' | 'lunette'>> { 'requested', 'lunette' }

local descriptor = schema.object {
  -- Drives the pointer from the desktop window in a headset session too. Off by default, because the desktop window's
  -- mouse input then reaches the scene whenever the window is used. Host input capture drives the pointer either way.
  headset = schema.default(schema.boolean())(false),
  -- Panel pixels that the cursor moves per unit of mouse motion while it is on a panel.
  pixelGain = schema.default(positive)(1),
  -- Radians that the cursor turns per unit of mouse motion while it is off panels.
  angularGain = schema.default(positive)(0.002),
  -- The fraction of the cursor's gains that remains while the precision modifier is held during a manipulation that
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
  -- Which cursor shows over a window panel, a monitor mirror, and a toolkit panel: the cursor that the target
  -- requests, the lunette cursor, or, over a monitor mirror, the host cursor wherever the mirror's image carries it.
  windowCursor = schema.default(policy) 'requested',
  mirrorCursor = schema.default(schema.enum<<'requested' | 'lunette' | 'host'>> { 'requested', 'lunette', 'host' }) 'requested',
  toolkitCursor = schema.default(policy) 'requested',
  -- Seconds without mouse input after which a headset session withdraws the cursor, so it does not hover whatever
  -- lies under it; the next mouse input brings it back where it was. The desktop simulator keeps it, and so do a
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
