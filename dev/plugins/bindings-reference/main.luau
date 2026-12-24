-- The reference run's desktop: the shipped desktop with this plugin last, so it starts after every other plugin.
local desktop = require '@lunette-desktop'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local bindingsReference = require './plugin'
local deadline = require './private/deadline'

desktop.run {
  patches = { { insert = { id = 'dev/bindings-reference', definition = bindingsReference.definition } } },
}

-- The deadline wraps the frame provider's update rather than living in the plugin, so it fails a run whose plugin
-- never activates. The wrapper raises nothing, and the provider protects the update it wraps.
local update = lovr.update
local elapsed = 0
function lovr.update(dt: number)
  if update then
    update(dt)
  end
  local failure
  elapsed, failure = deadline.advance(elapsed, dt, deadline.SECONDS)
  if failure then
    logging.report(failure, 'error')
    lovr.event.quit(1)
  end
end
