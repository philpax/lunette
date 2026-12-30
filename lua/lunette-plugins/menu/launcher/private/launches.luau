-- The launches whose first window has not yet taken the menu's place, and those that ended without one.

local launches = {}

-- Seconds after its start that a launch stops waiting for a window.
launches.EXPIRY = 60

export type Launch = {
  read name: string,
  read pose: Mat4,
  age: number,
  -- The window that took the place, which keeps it when its properties are resolved again.
  window: number?,
}

export type Launches = { [number]: Launch }

-- Seconds after a launch ends without a window for which a window can still come. A program that hands over to an
-- instance already running, or to a child of its own, ends well and at once, and the window comes from the other one. A
-- program that failed has nothing to hand over.
launches.HANDOVER, launches.FAILURE = 8, 1

-- A launch that ended without a window.
export type Ended = { read name: string, read reason: string?, left: number }

function launches.add(pending: Launches, process: number, name: string, pose: Mat4): ()
  pending[process] = { name = name, pose = pose, age = 0 }
end

-- The pose for a window of a process, which only the first window of a launch takes.
function launches.claim(pending: Launches, process: number, window: number): Mat4?
  local launch = pending[process]
  if not launch then
    return nil
  end
  if launch.window == nil then
    launch.window = window
  end
  return if launch.window == window then launch.pose else nil
end

function launches.forget(pending: Launches, process: number): Launch?
  local launch = pending[process]
  pending[process] = nil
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
      pending[process] = nil
    end
  end
end

return launches
