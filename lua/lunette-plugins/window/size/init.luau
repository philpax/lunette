-- Sets the size of the virtual monitor that applications see, and the largest size that a window can be resized to.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local frame = require '@lunette-contracts/frame'
local config = require '@self/config'

export type Config = config.Config
export type Settings = config.Settings

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/window-size',
  requires = { frame.capability },
  schema = config.schema,
  init = function(context: plugin.Context, settings: Settings): ()
    local largest, monitor = settings.largest, settings.monitor
    lunette.setWindowLimit { width = largest.width, height = largest.height }

    -- The compositor reports its outputs only once it runs, and it starts after the first frame. The default output is
    -- the first one and lives as long as the compositor.
    local applied = false
    local function apply(): ()
      local output = lunette.outputs()[1]
      if applied or not output or output.dead then
        return
      end
      applied = true
      if output.width ~= monitor.width or output.height ~= monitor.height then
        output:setMode { width = monitor.width, height = monitor.height }
      end
    end
    local frames: frame.Service = context:require(frame.capability)
    frames:onUpdate(context, {
      phase = 'input',
      run = function(_dt: number): ()
        apply()
      end,
    })
    apply()
  end,
}
