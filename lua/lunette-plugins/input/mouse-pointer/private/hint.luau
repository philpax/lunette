-- When to say that a key went nowhere because the keys are lunette's. The hint shows for a while and then stays away for a
-- while, however many keys follow, because a user who has read it needs no more.
local hint = {}

local TEXT = 'Keys go to lunette here'

-- Seconds that the hint shows, and seconds from its start until it can show again.
hint.SHOWN = 2
hint.INTERVAL = 6

-- Seconds since the hint last started.
export type Hint = { elapsed: number }

function hint.new(): Hint
  return { elapsed = math.huge }
end

-- Shows the hint for a swallowed key, unless it showed a short while ago.
function hint.start(state: Hint): ()
  if state.elapsed >= hint.INTERVAL then
    state.elapsed = 0
  end
end

function hint.advance(state: Hint, dt: number): ()
  state.elapsed += dt
end

function hint.text(state: Hint): string?
  return if state.elapsed < hint.SHOWN then TEXT else nil
end

return hint
