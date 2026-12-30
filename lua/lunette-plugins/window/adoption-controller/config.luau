local lunette = require '@lunette'
local schema = require '@lunette-plugin/schema'

local function adoptEvery(_window: lunette.Window): boolean
  return true
end

local descriptor = schema.object {
  -- Workspaces add an adopted window that has no workspace tag to the selected workspace.
  tags = schema.default(schema.array(schema.string { minLength = 1 })) {},
  -- Whether an application's later window opens in front of the window it came from. Otherwise the saved arrangement or
  -- the layout places it, as they place the first.
  atOrigin = schema.default(schema.boolean())(true),
  -- Metres in front of that window at which it opens.
  originGap = schema.default(schema.number { positive = true })(0.15),
  filter = schema.default(schema.callback(adoptEvery))(adoptEvery),
}

export type Config = schema.Input<typeof(descriptor)>
export type Settings = schema.Output<typeof(descriptor)>

return { schema = descriptor }
