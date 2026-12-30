local schema = require '@lunette-plugin/schema'

local descriptor = schema.object {
  -- Whether the panel is open. Opening and closing it saves this, so it opens at the next start as it was left.
  visible = schema.default(schema.boolean())(true),
  -- Where the panel first opens: metres ahead of the head, metres below eye level, and metres to the right in the panel's
  -- own plane. It returns to where a grab left it after that. The defaults place it beside the list of bindings.
  distance = schema.default(schema.number { positive = true })(0.6),
  drop = schema.default(schema.number())(0.7),
  side = schema.default(schema.number())(0.63),
  width = schema.default(schema.number { positive = true })(0.32),
  height = schema.default(schema.number { positive = true })(0.4),
}

export type Config = schema.Input<typeof(descriptor)>
export type Settings = schema.Output<typeof(descriptor)>

return { schema = descriptor }
