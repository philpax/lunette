local schema = require '@lunette-plugin/schema'

local descriptor = schema.object {
  -- The most entries the history keeps. A record beyond it discards the oldest entry.
  capacity = schema.default(schema.number { minimum = 1, integer = true })(100),
  -- The merge interval: the longest time, in seconds, between two records with one coalescing key that merge into one
  -- entry. It is distinct from the coalescing interval of manipulation sessions, which the interaction service owns.
  mergeInterval = schema.default(schema.number { minimum = 0 })(1),
}

export type Config = schema.Input<typeof(descriptor)>
export type Settings = schema.Output<typeof(descriptor)>

return { schema = descriptor }
