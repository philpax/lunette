local lunette = require '@lunette'
local schema = require '@lunette-plugin/schema'
local keys = require '@lunette-contracts/keys'
local rows = require './private/rows'
local validation = require './private/validation'

local MODIFIER = schema.enum<<lunette.ModifierName>>(lunette.modifierNames())
local MODIFIER_NAMES: { [string]: boolean } = {}
for _, name in lunette.modifierNames() do
  MODIFIER_NAMES[name] = true
end

local ACTION = schema.union {
  schema.object { kind = schema.literal<<'hide'>> 'hide' },
  schema.object { kind = schema.literal<<'layer'>> 'layer', layer = schema.string() },
  schema.object { kind = schema.literal<<'text'>> 'text', text = schema.string() },
  schema.object {
    kind = schema.literal<<'chord'>> 'chord',
    code = schema.number { minimum = 0, integer = true },
    modifiers = schema.array(MODIFIER),
  },
  schema.object { kind = schema.literal<<'custom'>> 'custom', name = schema.string() },
}
local KEY = schema.object {
  code = schema.optional(schema.number { minimum = 0, integer = true }),
  action = schema.optional(ACTION),
  label = schema.optional(schema.string()),
  width = schema.optional(schema.number { positive = true }),
  height = schema.optional(schema.number { positive = true }),
  x = schema.optional(schema.number { minimum = 0 }),
}
local ROWS = schema.array(schema.array(KEY))
local ARRANGEMENT = schema.object {
  name = schema.string(),
  rows = ROWS,
  layers = schema.optional(schema.map(ROWS)),
}
local MODIFIER_KEYS = schema.custom<<{ read [number]: lunette.ModifierName }>> {
  runtimeType = 'table',
  validate = function(value: unknown): { read [number]: lunette.ModifierName }
    assert(type(value) == 'table' and getmetatable(value) == nil, 'modifierKeys is a plain table keyed by evdev codes')
    for code, modifier in value :: { read [unknown]: unknown } do
      assert(
        type(code) == 'number' and code >= 0 and code % 1 == 0 and code < math.huge,
        'modifierKeys is keyed by evdev codes'
      )
      assert(type(modifier) == 'string' and MODIFIER_NAMES[modifier], 'modifierKeys contains modifier names')
    end
    return value :: { read [number]: lunette.ModifierName }
  end,
}
local KEYMAP = schema.object {
  name = schema.string(),
  rules = schema.optional(schema.string()),
  model = schema.optional(schema.string()),
  layout = schema.optional(schema.string()),
  variant = schema.optional(schema.string()),
  options = schema.optional(schema.string()),
}
-- Arrangements, their layers, and the saved choice refer to one another, so they are checked together. The default
-- arrangements come from `rows.defaults`.
local SCHEMA = schema.refine(schema.object {
  -- The arrangements the arrangement button cycles, in order.
  arrangements = schema.optional(schema.array(ARRANGEMENT)),
  -- The arrangement and layer shown, by name. The keyboard saves both as they change, so they last across reloads.
  arrangement = schema.optional(schema.string()),
  layer = schema.optional(schema.string()),
  -- The keymaps the keymap dropdown chooses between, in order. Each gives the names a seat's keymap is compiled from,
  -- and an absent name keeps the desktop's. Without keymaps, seats keep the desktop keymap.
  keymaps = schema.optional(schema.array(KEYMAP)),
  -- The chosen keymap, by name, which the keyboard saves as it changes.
  keymap = schema.optional(schema.string()),
  -- The size of a key of width one, and the space between two keys' faces, in metres.
  keyUnit = schema.default(schema.number { positive = true })(0.056),
  gap = schema.default(schema.number { minimum = 0 })(0.006),
  -- The size of the legends in metres, before the accessibility text scale. A legend too wide for its key shrinks.
  legendSize = schema.default(schema.number { positive = true })(0.024),
  modifierKeys = schema.default(MODIFIER_KEYS)(keys.MODIFIER_KEYS),
  locks = schema.default(schema.array(MODIFIER))(lunette.lockingModifierNames()),
})(function(settings: any): ()
  validation.arrangements(rows.arrangements(settings.arrangements), settings.arrangement, settings.layer)
  validation.keymaps(settings.keymaps or {}, settings.keymap)
  assert(settings.gap < settings.keyUnit, 'option gap is smaller than keyUnit')
end)

export type Config = schema.Input<typeof(SCHEMA)>
export type Arrangement = schema.Input<typeof(ARRANGEMENT)>
export type Keymap = schema.Input<typeof(KEYMAP)>
export type Settings = schema.Output<typeof(SCHEMA)>

return { schema = SCHEMA }
