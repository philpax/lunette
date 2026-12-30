-- Presses and drags a gizmo's handles with tracked fingertips. A fingertip that enters a handle from outside every
-- handle presses it: one seen in a tracked frame outside every handle of the gizmos shown. A fingertip already inside a
-- handle when a gizmo appears or when its tracking returns, and one that leaves a drag inside a handle, presses nothing
-- until it has left every handle. A drag that the press starts follows the fingertip along the handle's track and
-- commits once the fingertip leaves the track or loses tracking for longer than a grace period. A fingertip near a
-- gizmo, or dragging one, reports its hand as near, so the hand's ray stands down. Positions are in the workspace frame.
local interaction = require '@lunette-contracts/interaction'
local geometry = require '@lunette-plugins/manipulation/gizmo-geometry'

local touch = {}

export type Hand = 'left' | 'right'

-- A drag that a press started, and the session it drives.
export type Drag = { read drag: geometry.Drag, read control: interaction.SessionControl }

-- A gizmo a fingertip can touch: its placement this frame, and how to press a handle at a point on its track. A press
-- of the done handle starts no drag.
export type Touchable = {
  read placement: geometry.Placement?,
  read press: (geometry.Handle, vector) -> Drag?,
}

-- `fingertip` answers a hand's tracked fingertip, `near` hears a hand's nearness change, and `least` is the least
-- width a scale drag proposes.
export type Options = {
  read fingertip: (Hand) -> vector?,
  read near: (Hand, boolean) -> (),
  read least: number,
}

export type Touches = {
  read update: (Touches, number, { read [number]: Touchable }) -> (),
}

type State = {
  active: Drag?,
  -- Whether the fingertip may be inside a handle, so a press needs a tracked frame outside every handle first. It holds
  -- from the start, after tracking loss, and from when a gizmo appears.
  inside: boolean,
  near: boolean,
  untracked: number,
}

-- How far, in metres, a fingertip may stray from a handle's track before its drag commits.
touch.RELEASE = 0.04
-- How near, in metres, a fingertip comes to a handle before its hand reports near.
touch.NEAR = 0.05
-- How long, in seconds, a drag outlasts its fingertip's tracking loss.
touch.GRACE = 0.15

-- The index fingertip in LÖVR's hand skeleton.
local INDEX_TIP = 11
local HANDS: { Hand } = { 'left', 'right' }

-- The runtime-space position of a tracked bare hand's fingertip, from the runtime's poke pose or the skeleton, or nil
-- for an untracked hand or one that holds a controller.
function touch.fingertip(hand: Hand): vector?
  local headset = lovr.headset
  if not headset or not headset.getSkeleton then
    return nil
  end
  local device: 'hand/left' | 'hand/right' = if hand == 'left' then 'hand/left' else 'hand/right'
  if not headset.isTracked(device) then
    return nil
  end
  local skeleton = headset.getSkeleton(device)
  if not skeleton then
    return nil
  end
  local tipDevice: 'hand/left/poke' | 'hand/right/poke' = if hand == 'left' then 'hand/left/poke' else 'hand/right/poke'
  if headset.isTracked(tipDevice) then
    return vector.pack(headset.getPosition(tipDevice))
  end
  local tip = skeleton[INDEX_TIP]
  return if tip then vector.pack(tip[1], tip[2], tip[3]) else nil
end

-- Follows the active drag, and answers whether it continues.
local function follow(state: State, active: Drag, tip: vector?, dt: number, least: number): boolean
  if not active.control.session.live then
    return false
  end
  if tip == nil then
    state.untracked += dt
    if state.untracked > touch.GRACE then
      active.control:commit()
      return false
    end
    return true
  end
  state.untracked = 0
  local drag = active.drag
  if geometry.offTrack(drag.placement, drag.handle, tip) > touch.RELEASE then
    active.control:commit()
    return false
  end
  local point = geometry.pointOn(drag.placement, drag.handle, tip)
  if point then
    active.control:propose(geometry.propose(drag, point, least))
  end
  return true
end

-- Presses the handle that the fingertip entered, and answers whether it is inside one and near any.
local function reach(state: State, tip: vector, gizmos: { read [number]: Touchable }): (boolean, boolean)
  local near = false
  local touched: Touchable?, which: geometry.Handle?, placed: geometry.Placement? = nil, nil, nil
  for _, gizmo in gizmos do
    local placement = gizmo.placement
    if placement then
      if which == nil then
        which = geometry.touch(placement, tip)
        touched, placed = if which then gizmo else nil, if which then placement else nil
      end
      near = near or geometry.distance(placement, tip) <= touch.NEAR
    end
  end
  if touched and which and placed and not state.inside then
    state.active = touched.press(which, geometry.pointOn(placed, which, tip) or tip)
    state.untracked = 0
  end
  return which ~= nil, near
end

function touch.new(options: Options): Touches
  local states: { [Hand]: State } = {}
  for _, hand in HANDS do
    states[hand] = { active = nil, inside = true, near = false, untracked = 0 }
  end
  -- The gizmos that showed at the last update, so a gizmo that appears is seen.
  local shown: { [Touchable]: boolean } = {}
  return table.freeze {
    update = function(_self: Touches, dt: number, gizmos: { read [number]: Touchable }): ()
      local appeared = false
      local showing: { [Touchable]: boolean } = {}
      for _, gizmo in gizmos do
        if gizmo.placement then
          showing[gizmo] = true
          appeared = appeared or not shown[gizmo]
        end
      end
      shown = showing
      for _, hand in HANDS do
        local state = states[hand]
        if appeared then
          state.inside = true
        end
        local tip = options.fingertip(hand)
        local active = state.active
        if active and not follow(state, active, tip, dt, options.least) then
          state.active = nil
          state.inside = true
        end
        local near = state.active ~= nil
        if state.active == nil then
          if tip then
            local inside, close = reach(state, tip, gizmos)
            state.inside, near = inside, close or state.active ~= nil
          else
            state.inside = true
          end
        end
        if near ~= state.near then
          state.near = near
          options.near(hand, near)
        end
      end
    end,
  }
end

return touch
