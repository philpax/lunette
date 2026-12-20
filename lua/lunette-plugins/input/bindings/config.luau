local lunette = require '@lunette'
local schema = require '@lunette-plugin/schema'

local SCHEMA = schema.object {
  -- The lunette modifier, which marks the chords and mouse gestures that belong to lunette: `logo` is Super, and `alt`
  -- is the left Alt, because the right Alt is AltGr. Shift is not offered, because it chooses a key's level.
  modifier = schema.default(schema.enum<<lunette.ModifierName>> { 'logo', 'alt', 'control' }) 'logo',
}

export type Config = schema.Input<typeof(SCHEMA)>
export type Settings = schema.Output<typeof(SCHEMA)>

return { schema = SCHEMA }
