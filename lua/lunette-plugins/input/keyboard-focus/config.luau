local schema = require '@lunette-plugin/schema'

local SCHEMA = schema.object {
  -- How the mouse moves keyboard focus: `follow` gives it to the panel that the cursor moves onto, and `click` leaves it
  -- until a panel is clicked. A press with a controller, a hand, or the mouse gives focus either way, and the keys are
  -- lunette's while the cursor is on a titlebar, a frame, or a handle either way.
  rule = schema.default(schema.enum<<'follow' | 'click'>> { 'follow', 'click' }) 'follow',
  -- Whether a window that opens takes keyboard focus.
  opened = schema.default(schema.boolean())(true),
}

export type Config = schema.Input<typeof(SCHEMA)>
export type Settings = schema.Output<typeof(SCHEMA)>

return { schema = SCHEMA }
