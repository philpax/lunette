-- Bounds the reference run. The generator quits the run once it has written the reference, so a run whose generator
-- never activates, because a plugin it requires failed or still waits for a provider, would otherwise run until its
-- caller's timeout. The run's main.luau advances the deadline each frame, independently of plugin activation, and
-- quits with a failure on the frame that reaches it.

local deadline = {}

-- The run boots and writes the reference in about a second, so a run still going after this many seconds has stalled.
deadline.SECONDS = 30

-- Answers the run's elapsed seconds after a frame of `dt` seconds, and the failure to report on the frame that first
-- reaches `limit`. Later frames answer no failure, so the run reports and quits once. A negative or NaN step adds
-- nothing.
function deadline.advance(elapsed: number, dt: number, limit: number): (number, string?)
  if elapsed >= limit then
    return elapsed, nil
  end
  local after = if dt > 0 then elapsed + dt else elapsed
  if after < limit then
    return after, nil
  end
  return after,
    `bindings reference: the reference was not written within {limit} seconds, so the generator did not activate; `
      .. 'the log names the plugin that failed or the provider it waits for'
end

return deadline
