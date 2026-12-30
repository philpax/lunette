local schema = require '@lunette-plugin/schema'
local state = require './private/state'

local SCHEMA = schema.object {
  file = schema.default(schema.string { minLength = 1 })(state.FILE),
  -- How long after a window opens its title can still show that the application opened a saved window again, in seconds.
  -- Zero restores windows by the order in which they open alone.
  recognitionTime = schema.default(schema.number { minimum = 0, maximum = 600 })(30),
}

export type Config = schema.Input<typeof(SCHEMA)>
export type Settings = schema.Output<typeof(SCHEMA)>

return { schema = SCHEMA }
