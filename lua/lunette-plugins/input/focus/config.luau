local schema = require '@lunette-plugin/schema'

local SCHEMA = schema.object {
  -- Seconds a held key waits before it repeats, and repeats per second after, for every seat and for the keys a
  -- virtual source holds on a toolkit receiver. A rate of zero turns repeating off.
  repeatDelay = schema.default(schema.number { minimum = 0, maximum = 65.535 })(0.5),
  repeatRate = schema.default(schema.number { minimum = 0, maximum = 65535, integer = true })(50),
}

export type Config = schema.Input<typeof(SCHEMA)>
export type Settings = schema.Output<typeof(SCHEMA)>

return { schema = SCHEMA }
