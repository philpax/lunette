local schema = require '@lunette-plugin/schema'

local descriptor = schema.object {
  -- Metres that each workspace travels, and the seconds that the travel takes. The whole scene moves around the user, so
  -- both stay small.
  distance = schema.default(schema.number { minimum = 0, maximum = 2 })(0.35),
  duration = schema.default(schema.number { minimum = 0, maximum = 1 })(0.28),
}

export type Config = schema.Input<typeof(descriptor)>
export type Settings = schema.Output<typeof(descriptor)>

return { schema = descriptor }
