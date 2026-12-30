-- Presses and drags tiles with the tracked fingertips of bare hands. A fingertip that enters a solid tile from outside
-- presses it, drags the cursor as it moves across the volume, and releases it by drawing back towards the user. One
-- inside a tile as the switcher opens, or as its tracking returns, presses nothing until it has left every tile. One that
-- loses tracking for longer than a grace period lets go without a choice. Points are in the switcher's own space.
local volume = require './volume'

local touch = {}

export type Hand = 'left' | 'right'

export type Options = {
  -- A hand's tracked fingertip, or nil.
  read fingertip: (Hand) -> vector?,
  -- Hears a hand's nearness change, which stands its ray down.
  read near: (Hand, boolean) -> (),
  -- Answers whether the press took hold.
  read press: (Hand, volume.Tile, vector) -> boolean,
  read move: (Hand, vector) -> (),
  read release: (Hand) -> (),
  read abandon: (Hand) -> (),
}

type State = { start: vector?, inside: boolean, near: boolean, untracked: number }

export type Touches = {
  -- Advances both hands over the tiles that show.
  read update: (Touches, number, volume.Shape, { read [number]: volume.Tile }, cursor: vector) -> (),
  -- Forgets every press and withdraws the hands' nearness, as the switcher closes.
  read reset: (Touches) -> (),
}

-- How far back towards the user, in metres, a fingertip draws from where it pressed to release.
touch.RELEASE = 0.045
-- How near a tile, in metres, a fingertip stands its hand's ray down.
touch.NEAR = 0.05
-- How long, in seconds, a press outlasts its fingertip's tracking.
touch.GRACE = 0.15

-- The index fingertip in LÖVR's hand skeleton.
local INDEX_TIP = 11
local HANDS: { Hand } = { 'left', 'right' }

-- The runtime-space position of a tracked bare hand's fingertip, from the runtime's poke pose or the skeleton, or nil
-- for an untracked hand or one that holds a controller.
function touch.fingertip(hand: Hand): vector?
  local headset = lovr.headset
  local device: 'hand/left' | 'hand/right' = if hand == 'left' then 'hand/left' else 'hand/right'
  if not headset or not headset.getSkeleton or not headset.isTracked(device) then
    return nil
  end
  local skeleton = headset.getSkeleton(device)
  if not skeleton then
    return nil
  end
  local poke: 'hand/left/poke' | 'hand/right/poke' = if hand == 'left' then 'hand/left/poke' else 'hand/right/poke'
  if headset.isTracked(poke) then
    return vector.pack(headset.getPosition(poke))
  end
  local tip = skeleton[INDEX_TIP]
  return if tip then vector.pack(tip[1], tip[2], tip[3]) else nil
end

function touch.new(options: Options): Touches
  local states: { [Hand]: State } = {}
  for _, hand in HANDS do
    states[hand] = { start = nil, inside = true, near = false, untracked = 0 }
  end
  local function nearness(hand: Hand, state: State, near: boolean): ()
    if state.near ~= near then
      state.near = near
      options.near(hand, near)
    end
  end
  return table.freeze {
    update = function(
      _self: Touches,
      dt: number,
      shape: volume.Shape,
      tiles: { read [number]: volume.Tile },
      cursor: vector
    ): ()
      for _, hand in HANDS do
        local state = states[hand]
        local point = options.fingertip(hand)
        local start = state.start
        if start then
          if point then
            state.untracked = 0
            if point.z - start.z > touch.RELEASE then
              state.start, state.inside = nil, true
              options.release(hand)
            else
              options.move(hand, point)
            end
          else
            state.untracked += dt
            if state.untracked > touch.GRACE then
              state.start, state.inside = nil, true
              options.abandon(hand)
            end
          end
        elseif point then
          local tile, near = volume.holding(shape, tiles, cursor, point, touch.NEAR)
          if tile and not state.inside and options.press(hand, tile, point) then
            state.start, state.untracked = point, 0
          end
          state.inside = tile ~= nil
          nearness(hand, state, near)
        else
          state.inside = true
          nearness(hand, state, false)
        end
      end
    end,
    reset = function(_self: Touches): ()
      for hand, state in states do
        state.start, state.inside, state.untracked = nil, true, 0
        nearness(hand, state, false)
      end
    end,
  }
end

return touch
