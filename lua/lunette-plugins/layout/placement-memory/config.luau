local schema = require '@lunette-plugin/schema'

-- Where a surface was left: its position, its rotation as an angle about an axis, and its width in metres for a
-- surface that can be resized.
local placement = schema.object {
  position = schema.vector(),
  rotation = schema.array(schema.number(), { minLength = 4, maxLength = 4 }),
  width = schema.optional(schema.number { positive = true }),
}

export type Placement = schema.Output<typeof(placement)>

-- The placements this version writes, relative to the workspace frame. A later format is kept whole and read as
-- holding nothing, so this version neither applies nor overwrites it.
local FORMAT = 1

export type Placements = {
  read format: number,
  read entries: { read [string]: Placement },
}

local entries = schema.map(placement)

local function placements(value: unknown): Placements
  if type(value) ~= 'table' then
    error('placements are a table of a format and entries', 0)
  end
  local held = value :: { [unknown]: unknown }
  local format = held.format
  if type(format) ~= 'number' or format ~= math.floor(format) or format < 1 then
    error('placements declare a format that is a positive integer', 0)
  end
  if format == FORMAT then
    entries.parse(held.entries, 'entries')
  end
  return value :: Placements
end

local descriptor = schema.object {
  -- Saved by the plugin: each keyed surface's placement relative to the workspace frame, by placement key, written
  -- when the surface is dropped.
  placements = schema.default(schema.custom<<Placements>> { runtimeType = 'table', validate = placements }) {
    format = FORMAT,
    entries = {},
  },
  -- Saved before the workspace frame: placements in runtime space, read only for keys that `placements` lacks. The
  -- default frame is their reference, so they apply unchanged.
  placed = schema.default(schema.map(placement)) {},
}

export type Config = schema.Input<typeof(descriptor)>
export type Settings = schema.Output<typeof(descriptor)>

return { schema = descriptor, FORMAT = FORMAT }
