-- The launches whose first window has not yet taken the menu's place.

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

function launches.age(pending: Launches, dt: number): ()
  for process, launch in pending do
    launch.age += dt
    if launch.age >= launches.EXPIRY then
      pending[process] = nil
    end
  end
end

return launches
