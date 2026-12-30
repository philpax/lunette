-- Tells the user why a gesture or a chord that lunette took did nothing. The reason comes from the target's own state, so
-- every mechanism gives the same one. One notification shows at a time, and a refusal soon after another for the same
-- reason shows none, however long the user keeps trying, because the user already knows the reason.
local plugin = require '@lunette-plugin'
local contracts = require '@lunette-contracts/interaction'
local notifications = require '@lunette-contracts/notifications'

local refusals = {}

-- Seconds after a refusal in which another for the same reason shows no notification.
refusals.INTERVAL = 4

export type Refusals = {
  read report: (Refusals, contracts.Refusal) -> (),
  -- Advances the clock by seconds.
  read tick: (Refusals, number) -> (),
}

local MISSING = 'No panel is selected or under the cursor.'
local LOCKED = 'The transform lock is on.'
local BUSY = 'Another manipulation holds the panel.'
local UNSUPPORTED = 'This panel does not allow it.'

local ACTIONS: { [contracts.RefusedAction]: boolean } = { move = true, rotate = true, scale = true, adjust = true }

function refusals.new(context: plugin.Context, sessionOf: (contracts.Target) -> contracts.Session?): Refusals
  local connected = plugin.connectOptional(context, 'interaction/notifications', notifications.capability)
  local toast: notifications.Handle? = nil
  local quiet = 0
  local latest: string? = nil

  local function reason(target: contracts.Target?): string
    if target == nil or target.dead or target.hidden then
      return MISSING
    elseif target.transformLocked then
      return LOCKED
    elseif sessionOf(target) then
      return BUSY
    end
    return UNSUPPORTED
  end

  return {
    report = function(_self: Refusals, refusal: contracts.Refusal): ()
      if not ACTIONS[refusal.action] then
        error('interaction: refused names an action, not ' .. tostring(refusal.action), 3)
      end
      local connection = connected()
      if connection == nil then
        return
      end
      local body = reason(refusal.target)
      local repeated = quiet > 0 and body == latest
      quiet, latest = refusals.INTERVAL, body
      if repeated then
        return
      end
      if toast and not toast.dead then
        toast:dismiss()
      end
      toast = connection.service:notify(connection.owner, {
        title = `Cannot {refusal.action} the panel`,
        body = body,
        level = 'warning',
      })
    end,
    tick = function(_self: Refusals, dt: number): ()
      quiet = math.max(quiet - dt, 0)
    end,
  }
end

return refusals
