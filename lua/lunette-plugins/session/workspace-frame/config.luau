local schema = require '@lunette-plugin/schema'

local descriptor = schema.object {
  -- Where the headset runtime supports it, the recenter action also moves the runtime's shared origin, so applications
  -- beneath lunette follow the recenter.
  runtimeRecenter = schema.default(schema.boolean())(true),
  -- The next recenter takes the head's full orientation rather than only its yaw. Saved by the lying-down toggle.
  lyingDown = schema.default(schema.boolean())(false),
}

export type Config = schema.Input<typeof(descriptor)>
export type Settings = schema.Output<typeof(descriptor)>

return { schema = descriptor }
