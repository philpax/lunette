local schema = require '@lunette-plugin/schema'

local descriptor = schema.object {
  -- Whether the panel is open. Opening and closing it saves this, so it opens at the next start as it was left.
  visible = schema.default(schema.boolean())(true),
  -- Where the panel first opens: metres ahead of the head, and metres below eye level. It returns to where a grab left it
  -- after that. The default is low enough that a controller held at the waist still points over it at the titlebars of the
  -- windows ahead.
  distance = schema.default(schema.number { positive = true })(0.6),
  drop = schema.default(schema.number())(0.7),
}

export type Config = schema.Input<typeof(descriptor)>
export type Settings = schema.Output<typeof(descriptor)>

return { schema = descriptor }
