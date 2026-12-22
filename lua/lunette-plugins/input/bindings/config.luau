local lunette = require '@lunette'
local schema = require '@lunette-plugin/schema'
local bindings = require '@lunette-contracts/bindings'

local MODIFIERS = { 'lunette', 'logo', 'alt', 'control', 'shift' }

local SCHEMA = schema.object {
  -- The leader, a chord that is always lunette's, whichever target holds keyboard focus. It arms lunette for the next
  -- chord or mouse gesture, as if the lunette modifier were held for it. `key` is a LÖVR key name other than a modifier,
  -- and `lunette` among the modifiers stands for the lunette modifier.
  leader = schema.default(schema.object {
    key = schema.string(),
    modifiers = schema.default(schema.array(schema.enum<<bindings.Modifier>>(MODIFIERS :: any))) {},
  }) { key = 'space', modifiers = { 'lunette' } },
  -- The lunette modifier, which marks the chords and mouse gestures that belong to lunette: `logo` is Super, and `alt`
  -- is the left Alt, because the right Alt is AltGr. Shift is not offered, because it chooses a key's level.
  modifier = schema.default(schema.enum<<lunette.ModifierName>> { 'logo', 'alt', 'control' }) 'logo',
}

export type Config = schema.Input<typeof(SCHEMA)>
export type Settings = schema.Output<typeof(SCHEMA)>

return { schema = SCHEMA }
