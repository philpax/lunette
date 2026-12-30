-- Tells a controller or a hand that is there from one that is switched off. A runtime can go on reporting the last pose
-- of a controller that the user switched off, as tracked. A device that is on reports a slightly different pose with every
-- sample, even on a table, so a pose that repeats exactly for a while comes from no device.
local presence = {}

-- Seconds for which a pose repeats before its device counts as off. A tracker can miss a few samples.
presence.SILENT = 1

export type State = {
  pose: { number }?,
  repeated: number,
}

function presence.new(): State
  return { pose = nil, repeated = 0 }
end

-- Advances by a frame, and answers whether the device is there. It is there again with the first pose that differs.
function presence.update(state: State, tracked: boolean, pose: { number }, dt: number): boolean
  if not tracked then
    state.pose, state.repeated = nil, 0
    return false
  end
  local last = state.pose
  local same = last ~= nil
  for index, value in pose do
    same = same and last ~= nil and last[index] == value
  end
  state.pose = pose
  state.repeated = if same then state.repeated + dt else 0
  return state.repeated < presence.SILENT
end

return presence
