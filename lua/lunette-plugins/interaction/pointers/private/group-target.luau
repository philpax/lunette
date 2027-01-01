-- Adapts a set of targets to one rigid frame. A live frame uses the poses and widths captured at its start.
local contracts = require '@lunette-contracts/interaction'
local vocabulary = require '@lunette-contracts/vocabulary'
local targetState = require './target-state'

type Target = contracts.Target
type TargetState = contracts.TargetState
type Reason = 'hidden' | 'target'

export type Member = {
  read target: Target,
  read start: TargetState,
  posed: boolean,
  scaled: boolean,
  -- Whether a scale has changed the member's curve, which keeps its bend.
  bent: boolean,
}

type Frame = {
  read members: { Member },
  read centre: vector,
  read width: number?,
  pose: Mat4,
  scale: number?,
}

export type Group = {
  read start: () -> TargetState,
  read finish: () -> (),
  read remaining: () -> { Member },
  read prune: (contracts.Surface?) -> Reason?,
  read restore: () -> (),
}

local groupTarget = {}

local function available(target: Target): boolean
  return not target.dead and not target.hidden
end

local function capture(targets: { read [number]: Target }, pivot: vector?): Frame
  local members: { Member } = {}
  local sum, width, scalable = vector.zero, 0, true
  for _, target in targets do
    if not available(target) then
      continue
    end
    local start = targetState.pick(targetState.checked(target:state(), "a group member's state"), targetState.ALL)
    local pose = start.pose
    if pose == nil then
      error('interaction: a group member has a pose', 0)
    end
    sum += vector.pack(pose:getPosition())
    if start.scale and target.supports.scale then
      width = math.max(width, start.scale)
    else
      scalable = false
    end
    members[#members + 1] = { target = target, start = start, posed = false, scaled = false, bent = false }
  end
  local centre = pivot or (if #members > 0 then sum / #members else vector.zero)
  local scale = if scalable and vocabulary.positiveSize(width) then width else nil
  return {
    members = members,
    centre = centre,
    width = scale,
    pose = lovr.math.newMat4():translate(centre),
    scale = scale,
  }
end

local function view(frame: Frame): TargetState
  return table.freeze { pose = lovr.math.newMat4(frame.pose), scale = frame.scale }
end

-- Each member can reduce the requested change. The most restrictive ratio applies to the whole frame.
local function limitScale(frame: Frame, scale: number): number
  local width = frame.width
  if width == nil or not vocabulary.positiveSize(scale) then
    error('interaction: a group scale requires scalable members and a positive finite width', 0)
  end
  local requested = scale / width
  local factor = requested
  for _, member in frame.members do
    local start = assert(member.start.scale)
    local limited = member.target:limit({ scale = start * requested }).scale
    if not limited or not vocabulary.positiveSize(limited) then
      error('interaction: a group member must limit scale to a positive finite width', 0)
    end
    local ratio = limited / start
    factor = if requested > 1 then math.min(factor, ratio) else math.max(factor, ratio)
  end
  return if factor == requested then scale else factor * width
end

local function apply(frame: Frame, proposal: TargetState): ()
  local pose, width = proposal.pose, proposal.scale
  if pose == nil and width == nil then
    return
  end
  local nextPose = pose or frame.pose
  local nextWidth = width or frame.scale
  local factor = if nextWidth and frame.width then nextWidth / frame.width else 1
  local delta = lovr.math.newMat4(nextPose):translate(-frame.centre)
  local atStart = targetState.same('pose', { pose = nextPose }, { pose = lovr.math.newMat4():translate(frame.centre) })
  for _, member in table.clone(frame.members) do
    if not available(member.target) or member.target.transformLocked then
      continue
    end
    local start = assert(member.start.pose)
    local offset = vector.pack(start:getPosition()) - frame.centre
    local memberPose = if atStart and (factor == 1 or offset == vector.zero)
      then lovr.math.newMat4(start)
      else lovr.math.newMat4(delta):translate(offset * (factor - 1)):mul(start)
    local memberWidth = if width then assert(member.start.scale) * factor else nil
    member.posed = member.posed or pose ~= nil or offset ~= vector.zero
    member.scaled = member.scaled or width ~= nil
    local bend = if memberWidth
      then targetState.scaledBend(member.target, member.start, memberWidth, member.bent)
      else nil
    member.bent = member.bent or bend ~= nil
    member.target:apply { pose = if member.posed then memberPose else nil, scale = memberWidth, curvature = bend }
  end
  frame.pose = lovr.math.newMat4(nextPose)
  frame.scale = nextWidth
end

function groupTarget.new(targets: { read [number]: Target }, pivot: vector?): (Target, Group)
  local live: Frame? = nil
  local function members(): { read [number]: Target }
    local frame = live
    if frame == nil then
      return targets
    end
    local result: { Target } = {}
    for _, member in frame.members do
      result[#result + 1] = member.target
    end
    return table.freeze(result)
  end
  local methods = {
    state = function(_self: Target): TargetState
      return view(live or capture(targets, pivot))
    end,
    limit = function(_self: Target, proposal: TargetState): TargetState
      if proposal.contentSize or proposal.curvature then
        error('interaction: a group supports only pose and scale', 0)
      end
      local pose, width = proposal.pose, proposal.scale
      if pose then
        for _, value in { pose:unpack(true) } do
          if value ~= value or math.abs(value) == math.huge then
            error('interaction: a proposed pose has finite elements', 0)
          end
        end
        -- Scale changes widths and offsets, not the basis of the frame.
        local x, y, z = pose:getPosition()
        pose = lovr.math.newMat4():translate(x, y, z):rotate(pose:getOrientation())
      end
      return { pose = pose, scale = if width then limitScale(live or capture(targets, pivot), width) else nil }
    end,
    apply = function(_self: Target, proposal: TargetState, _anchor: contracts.Anchor?): ()
      apply(assert(live, 'interaction: a group applies through a live session'), proposal)
    end,
  }
  local target = setmetatable({}, {
    __index = function(_view: unknown, key: unknown): unknown
      if key == 'members' then
        return members()
      elseif key == 'dead' or key == 'hidden' or key == 'transformLocked' then
        for _, member in members() do
          if
            (key == 'dead' and member.dead and not member.hidden)
            or (key == 'hidden' and member.hidden)
            or (key == 'transformLocked' and member.transformLocked and available(member))
          then
            return true
          end
        end
        return false
      elseif key == 'resizing' then
        return false
      elseif key == 'supports' then
        local scalable = true
        for _, member in members() do
          scalable = scalable and member.supports.scale == true
        end
        return table.freeze { pose = true, scale = scalable, contentSize = false, curvature = false }
      end
      return (methods :: { [unknown]: unknown })[key]
    end,
    __newindex = function(): ()
      error('interaction: a target is read-only', 2)
    end,
  })
  return (target :: any) :: Target,
    {
      start = function(): TargetState
        live = capture(targets, pivot)
        return view(assert(live))
      end,
      finish = function(): ()
        live = nil
      end,
      remaining = function(): { Member }
        return assert(live).members
      end,
      prune = function(removed: contracts.Surface?): Reason?
        local entries = assert(live).members
        local reason: Reason? = nil
        for index = #entries, 1, -1 do
          local member = entries[index].target
          local closed = removed ~= nil and member.surface == removed
          if closed or not available(member) then
            if member.hidden and not closed then
              reason = 'hidden'
            elseif reason == nil then
              reason = 'target'
            end
            table.remove(entries, index)
          end
        end
        return if #entries == 0 then reason else nil
      end,
      restore = function(): ()
        for _, member in assert(live).members do
          local touched = { pose = member.posed, scale = member.scaled, curvature = member.bent }
          local restore = targetState.pick(member.start, touched)
          if member.posed or member.scaled then
            member.target:apply(member.target:limit(restore))
          end
        end
      end,
    }
end

return groupTarget
