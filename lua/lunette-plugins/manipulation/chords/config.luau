local schema = require '@lunette-plugin/schema'

local SCHEMA = schema.object {
  -- The distance in metres that one nudge moves the selected panel within its plane or in depth.
  nudge = schema.default(schema.number { positive = true, maximum = 1 })(0.01),
}

export type Config = schema.Input<typeof(SCHEMA)>
export type Settings = schema.Output<typeof(SCHEMA)>

return { schema = SCHEMA }
