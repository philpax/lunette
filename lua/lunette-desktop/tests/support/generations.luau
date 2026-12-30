-- Checks that a reload leaves one generation of the desktop's native resources.
local testing = require '@testing'
local expect = testing.expect

local generations = {}

local function live(list: { read [number]: { read dead: boolean } }): number
  local count = 0
  for _, handle in ipairs(list) do
    if not handle.dead then
      count += 1
    end
  end
  return count
end

-- The processes started so far other than the shell in which each generation reads the host's environment.
function generations.programs(list: { any }): number
  local count = 0
  for _, process in list do
    if process.argv[1] ~= 'sh' then
      count += 1
    end
  end
  return count
end

-- Expects that the reload spawned no program past `processes`, closed no window, and left each native subscription held
-- by its one provider. The error stream and the recovery plugin each subscribe to native errors.
function generations.expectReleased(native: testing.Native, processes: number, label: string)
  local events = native.events
  expect.equal(generations.programs(events.spawned), processes, label .. ' spawns no program')
  expect.truthy(events.closed == 0 and live(events.windows) == #events.windows, label .. ' closes no window')
  for name, count in { onWindowOpened = 3, onMonitorAdded = 1, onError = 2 } do
    expect.equal(native.subscriptionCount(name), count, label .. ' leaves the expected ' .. name .. ' subscriptions')
  end
  expect.equal(live(events.seats), 3, label .. ' releases the previous seats, of the two lasers and the mouse')
end

-- The live seat the right hand holds, or nil when the right hand holds none.
function generations.rightSeat(native: testing.Native): { read focus: unknown }?
  for _, seat in ipairs(native.events.seats) do
    if not seat.dead and seat.name == 'laser.right' then
      return seat
    end
  end
  return nil
end

return generations
