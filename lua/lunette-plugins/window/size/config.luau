local schema = require '@lunette-plugin/schema'

local descriptor = schema.object {
  -- The virtual monitor that applications see, in pixels. An application chooses its first size within it, and a
  -- fullscreen one fills it, so a larger monitor costs a fullscreen game more to draw. X11 windows never exceed it.
  monitor = schema.default(schema.object {
    width = schema.default(schema.number { minimum = 640, maximum = 8192, integer = true })(2560),
    height = schema.default(schema.number { minimum = 480, maximum = 8192, integer = true })(1440),
  }) { width = 2560, height = 1440 },
  -- The largest window, in logical pixels. A window can always be as large as the monitor.
  largest = schema.default(schema.object {
    width = schema.default(schema.number { minimum = 640, maximum = 16384, integer = true })(8192),
    height = schema.default(schema.number { minimum = 480, maximum = 16384, integer = true })(8192),
  }) { width = 8192, height = 8192 },
}

export type Config = schema.Input<typeof(descriptor)>
export type Settings = schema.Output<typeof(descriptor)>

return { schema = descriptor }
