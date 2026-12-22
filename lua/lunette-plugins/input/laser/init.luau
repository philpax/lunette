-- Each activation owns its hand registry. Owner effects release pointers and owned seats.
-- See lua/lunette-plugins/laser/README.md for the options and hooks.

local plugin = require '@lunette-plugin'
local contracts = require '@lunette-contracts/laser'
local interaction = require '@lunette-contracts/interaction'
local input = require '@self/private/input'
local inspection = require '@lunette-contracts/inspection'
local theme = require '@lunette-contracts/theme'
local style = require '@self/private/style'
local clientPixels = require '@lunette-plugins/graphics/client-pixels'
local registrations = require '@lunette-plugins/input/binding-registrations'
local beam = require '@self/private/beam'
local specs = require '@self/private/specs'

export type Service = contracts.Service
export type Owner = contracts.Owner
export type Options = contracts.Options
export type Laser = contracts.Laser
export type Hand = contracts.Hand
export type Surface = contracts.Surface
export type Input = contracts.Input

local config = require '@self/config'

export type ReadBase = config.ReadBase
export type ReadInput = config.ReadInput
export type DrawBase = config.DrawBase
export type Draw = config.Draw
export type Mapping = input.Mapping
export type Settings = config.Settings
export type Config = config.Config
export type Beam = config.Beam
export type Stages = config.Stages
export type StagesBase = config.StagesBase
export type StagesHook = config.StagesHook

local HANDS: { Hand } = { 'left', 'right' }

local function build(context: plugin.Context, settings: Settings): Service
  -- The published service is revoked with this activation, so its methods need no liveness guard. Lasers
  -- outlive the call that made them, so they check the activation themselves.
  local themes = context:require(theme.capability)
  -- The theme service resolves a new table on each change, so its identity tells a change apart.
  local applied: theme.Theme? = nil
  local bound = registrations.connect(context, 'laser/bindings', specs.of(settings.buttons, settings.faceButtons))
  -- Either hand's lower face button holds the precision modifier for both lasers. Tracking is not consulted, so a hold
  -- that spans a tracking loss stays one hold.
  local function precise(): boolean
    local headset = lovr.headset
    if not headset or not bound:applies('precision', 'controllers') then
      return false
    end
    for _, hand in HANDS do
      if input.faceButton(headset, hand, settings.faceButtons.lower) then
        return true
      end
    end
    return false
  end
  local state: beam.State
  local function refreshStyle(): ()
    if not state.active or not context:active() then
      return
    end
    local current = themes:current()
    if applied == current then
      return
    end
    for _, target in ipairs(state.lasers) do
      target.style = style.resolve(current, settings.style, target.styleOverrides)
    end
    applied = current
  end
  state = {
    active = true,
    context = context,
    lasers = {},
    iconShaders = clientPixels.shaders(context, function(): boolean
      return state.active
    end),
    themes = themes,
    refreshStyle = refreshStyle,
    precise = precise,
  }
  context:effect(function(): () -> ()
    return function(): ()
      state.active = false
      for _, target in ipairs(beam.live(state)) do
        target:destroy()
      end
      state.lasers = {}
    end
  end)
  local service = {
    inspect = function(_self: Service): inspection.Snapshot
      local result: { inspection.Registration } = {}
      local ownedSeats = 0
      for _, target in ipairs(state.lasers) do
        if target.ownsSeat and not target.seat.dead then
          ownedSeats += 1
        end
        result[#result + 1] = inspection.registration(
          'laser',
          'laser.attach',
          target.owner,
          target.hand,
          state.active and context:owns(target.owner) and not target.dead,
          {
            hand = target.hand,
            device = target.device,
            seatId = target.seat.id,
            seatDead = target.seat.dead,
            ownsSeat = target.ownsSeat,
            input = target.input ~= nil,
          }
        )
      end
      return inspection.snapshot(
        result,
        { active = state.active, ownedSeats = ownedSeats },
        { 'input sampling and vibration require callbacks' }
      )
    end,
    -- A hand has one laser: attach answers the owner's own, makes one for a free hand, and raises for a hand
    -- another owner holds.
    attach = function(_self: Service, owner: Owner, options: Options?): { Laser }
      state.context:checkOwner(owner)
      local held: { [Hand]: beam.Laser } = {}
      for _, target in ipairs(state.lasers) do
        if not target.dead then
          if target.owner ~= owner then
            error("laser: the '" .. target.hand .. "' hand already has a laser another owner holds", 2)
          end
          held[target.hand] = target
        end
      end
      local attached: { Laser } = {}
      for _, hand in ipairs(HANDS) do
        attached[#attached + 1] = held[hand] or beam.new(state, settings, owner, hand, options)
      end
      return attached
    end,
    update = function(_self: Service, surfaces: { read [number]: Surface }): ()
      for _, target in ipairs(beam.live(state)) do
        target:update(surfaces)
      end
    end,
    draw = function(_self: Service, pass: Pass): ()
      for _, target in ipairs(beam.live(state)) do
        target:draw(pass)
      end
    end,
    pointer = function(_self: Service, hand: Hand): interaction.Pointer?
      if hand ~= 'left' and hand ~= 'right' then
        error('laser pointer: the hand is left or right, not ' .. tostring(hand), 2)
      end
      for _, target in ipairs(beam.live(state)) do
        if target.hand == hand then
          return target.pointer
        end
      end
      return nil
    end,
    faceButton = function(_self: Service, hand: Hand, role: contracts.FaceButton): boolean
      if hand ~= 'left' and hand ~= 'right' then
        error('laser faceButton: the hand is left or right, not ' .. tostring(hand), 2)
      end
      if role ~= 'lower' and role ~= 'upper' then
        error('laser faceButton: the role is lower or upper, not ' .. tostring(role), 2)
      end
      local headset = lovr.headset
      if not headset then
        return false
      end
      return input.faceButton(
        headset,
        hand,
        if role == 'lower' then settings.faceButtons.lower else settings.faceButtons.upper
      )
    end,
    precision = function(_self: Service): number?
      return if precise() then settings.precision.fraction else nil
    end,
  }
  refreshStyle()
  return service
end

return plugin.provider<<Config, Settings, Service>> {
  name = 'laser',
  capability = contracts.capability,
  requires = { interaction.capability, theme.capability },
  schema = config.schema,
  migrateSaved = config.migrateSaved,
  build = build,
}
