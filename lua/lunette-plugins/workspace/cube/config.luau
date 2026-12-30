local schema = require '@lunette-plugin/schema'

local descriptor = schema.object {
  -- Metres from the head to the cursor's tile as the switcher opens, and metres below eye level.
  distance = schema.default(schema.number { minimum = 0.3, maximum = 3 })(0.75),
  drop = schema.default(schema.number { minimum = -1, maximum = 1 })(0.1),
  -- The side of a tile and the space between two tiles, in metres.
  tile = schema.default(schema.number { minimum = 0.05, maximum = 0.5 })(0.15),
  gap = schema.default(schema.number { minimum = 0, maximum = 0.3 })(0.035),
  -- How far tiles between the eye and the cursor fade: 0 leaves them opaque, and 1 removes them.
  thinning = schema.default(schema.number { minimum = 0, maximum = 1 })(0.9),
  -- How far the scene behind the switcher darkens.
  dim = schema.default(schema.number { minimum = 0, maximum = 1 })(0.85),
  -- The most panels that the switcher draws in one frame. The tiles nearest the cursor take them first, and pinned panels
  -- take what is left.
  panels = schema.default(schema.number { minimum = 0, integer = true })(96),
  -- Whether a fingertip presses and drags tiles.
  touch = schema.default(schema.boolean())(true),
}

export type Config = schema.Input<typeof(descriptor)>
export type Settings = schema.Output<typeof(descriptor)>

return { schema = descriptor }
