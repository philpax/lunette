-- The launches whose first window has not yet taken the menu's place, and those that ended without one.

local placement = require '@lunette-contracts/placement'

local launches = {}

-- Seconds after its start that a launch stops waiting for a window.
launches.EXPIRY = 60

export type Launch = {
  read name: string,
  -- The application ids, in lower case, that tell its window when another process connects for it.
  read ids: { string },
  -- Where the first window opens, or nil where the ordinary rules place it.
  read pose: Mat4?,
  age: number,
  -- The window that took the place, which keeps it when its properties are resolved again.
  window: number?,
  handoff: placement.LaunchHandoff?,
}

export type Launches = { [number]: Launch }

-- Seconds after a launch ends without a window for which a window can still come. A program that hands over to an
-- instance already running, or to a child of its own, ends well and at once, and the window comes from the other one. A
-- program that failed has nothing to hand over.
launches.HANDOVER, launches.FAILURE = 8, 1

-- A launch that ended without a window.
export type Ended = { read name: string, read reason: string?, left: number }

export type Started = {
  read name: string,
  read ids: { string },
  read pose: Mat4?,
  read handoff: placement.LaunchHandoff?,
}

function launches.add(pending: Launches, process: number, started: Started): ()
  pending[process] = { name = started.name, ids = started.ids, pose = started.pose, age = 0, handoff = started.handoff }
end

-- The launch that a window belongs to: that of its process, or the newest that expects its application id. An X11
-- window belongs to the process of the X11 bridge, whatever program opened it.
local function launchOf(pending: Launches, process: number?, appId: string?, window: number): Launch?
  local launch = if process then pending[process] else nil
  if launch or not appId then
    return launch
  end
  local id = string.lower(appId)
  for _, candidate in pending do
    if candidate.window == window then
      return candidate
    elseif candidate.window == nil and table.find(candidate.ids, id) and (not launch or candidate.age < launch.age) then
      launch = candidate
    end
  end
  return launch
end

local function claim(pending: Launches, process: number?, appId: string?, window: number): Launch?
  local launch = launchOf(pending, process, appId, window)
  if not launch then
    return nil
  end
  if launch.window == nil then
    launch.window = window
  end
  return if launch.window == window then launch else nil
end

-- The first window keeps its pose when the rules resolve it again.
function launches.claim(pending: Launches, process: number?, appId: string?, window: number): Mat4?
  local launch = claim(pending, process, appId, window)
  return if launch then launch.pose else nil
end

function launches.takeHandoff(
  pending: Launches,
  process: number?,
  appId: string?,
  window: number
): placement.LaunchHandoff?
  local launch = claim(pending, process, appId, window)
  if not launch then
    return nil
  end
  local handoff = launch.handoff
  launch.handoff = nil
  return handoff
end

function launches.forget(pending: Launches, process: number): Launch?
  local launch = pending[process]
  pending[process] = nil
  if launch and launch.handoff then
    launch.handoff.hold:dispose()
    launch.handoff = nil
  end
  return launch
end

-- Notes that a launch ended, unless it had a window. `reason` says how a program failed, and is nil for one that ended
-- well.
function launches.finish(ended: { Ended }, launch: Launch, reason: string?): ()
  if launch.window == nil then
    table.insert(ended, {
      name = launch.name,
      reason = reason,
      left = if reason then launches.FAILURE else launches.HANDOVER,
    })
  end
end

-- Takes a window that opened as the one that a program handed over to. The oldest launch that ended well has it, or the
-- oldest that failed, because which program the window belongs to is not known.
function launches.opened(ended: { Ended }): ()
  for index, launch in ended do
    if launch.reason == nil then
      table.remove(ended, index)
      return
    end
  end
  table.remove(ended, 1)
end

-- The ended launches for which no window came in time, which it forgets.
function launches.overdue(ended: { Ended }, dt: number): { Ended }
  local due: { Ended } = {}
  for index = #ended, 1, -1 do
    local launch = ended[index]
    launch.left -= dt
    if launch.left <= 0 then
      table.remove(ended, index)
      table.insert(due, 1, launch)
    end
  end
  return due
end

function launches.age(pending: Launches, dt: number): ()
  for process, launch in pending do
    launch.age += dt
    if launch.age >= launches.EXPIRY then
      launches.forget(pending, process)
    end
  end
end

return launches
