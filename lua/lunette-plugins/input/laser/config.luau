local lunette = require '@lunette'
local schema = require '@lunette-plugin/schema'
local contracts = require '@lunette-contracts/laser'
local interaction = require '@lunette-contracts/interaction'
local gain = require '@lunette-plugins/manipulation/gain'
local pipeline = require './private/pipeline'
local triggerLock = require './private/trigger-lock'
local style = require './private/style'
local input = require './private/input'
local dragIcon = require './private/drag-icon'
local clientPixels = require '@lunette-plugins/graphics/client-pixels'
local visibility = require './private/visibility'

-- The record a draw hook receives: the contract's laser and the provider state its drawing reads.
export type Beam = {
  read hand: contracts.Hand,
  read device: input.Device,
  read controller: input.Device,
  read seat: lunette.Seat,
  read ownsSeat: boolean,
  read readInput: (contracts.Hand) -> contracts.Input?,
  read pointer: interaction.Pointer,
  read style: style.Style,
  read input: contracts.Input?,
  -- The beam's opacity from 0 to 1, which a draw hook multiplies into its colours. A hook is not called at zero.
  read visibility: number,
  -- The geometry and shaders that draw the icon of a drag the seat carries.
  read icon: dragIcon.State,
  read iconShaders: clientPixels.Shaders,
  read dead: boolean,
  read update: (Beam, { read [number]: contracts.Surface }) -> (),
  read draw: (Beam, Pass) -> (),
  read vibrate: (Beam) -> boolean,
  read destroy: (Beam) -> boolean,
}

export type ReadBase = (contracts.Hand) -> contracts.Input?
export type ReadInput = (contracts.Hand, ReadBase) -> contracts.Input?
export type DrawBase = (Beam, Pass) -> ()
export type Draw = (Beam, Pass, DrawBase) -> ()
export type Stages = pipeline.Stages
-- The default stages that the filter, gain, and precision options configure.
export type StagesBase = (contracts.Hand) -> Stages
export type StagesHook = (contracts.Hand, StagesBase) -> Stages

local function readInput(hand: contracts.Hand, base: ReadBase): contracts.Input?
  return base(hand)
end
local function drawLaser(laser: Beam, pass: Pass, base: DrawBase): ()
  base(laser, pass)
end
local function defaultStages(hand: contracts.Hand, base: StagesBase): Stages
  return base(hand)
end

local CONTROL = schema.enum<<DeviceButton>> {
  'trigger',
  'thumbstick',
  'thumbrest',
  'thumbtap',
  'touchpad',
  'grip',
  'menu',
  'a',
  'b',
  'x',
  'y',
  'dpup',
  'dpdown',
  'dpleft',
  'dpright',
  'shoulder',
  'nib',
}
local BUTTON = schema.enum<<lunette.PointerButton>> { 'left', 'right', 'middle', 'back', 'forward' }
local MAPPING = schema.object { control = CONTROL, button = BUTTON }
-- The profile buttons that act as each hand's lower and upper face buttons, which bindings name by role. A controller
-- whose hands carry different labels, such as Touch, reports x and y on the left hand and a and b on the right; one
-- labelled alike on both hands, such as Index, reports a and b on each. A profile without face buttons, such as Vive
-- wands, names other buttons here.
local FACE_BUTTONS = schema.object {
  lower = schema.array(CONTROL, { minLength = 1 }),
  upper = schema.array(CONTROL, { minLength = 1 }),
}
local STYLE = style.configuration
local OVERLAY_BEAM = schema.enum<<visibility.Mode>> { 'engaged', 'always' }
local NONNEGATIVE = schema.number { minimum = 0 }
local POSITIVE = schema.number { positive = true }
local FRACTION = schema.number { minimum = 0, maximum = 1 }
-- The adaptive filter: cutoffs in hertz, betas in hertz per metre per second and per radian per second, and the lag
-- bounds in metres and radians. docs/development/ui/manipulation.md#gain-and-filtering describes every stage.
local FILTER = schema.object {
  enabled = schema.default(schema.boolean())(true),
  minCutoff = schema.default(POSITIVE)(2),
  derivativeCutoff = schema.default(POSITIVE)(5),
  positionBeta = schema.default(NONNEGATIVE)(40),
  rotationBeta = schema.default(NONNEGATIVE)(4),
  lagDistance = schema.default(POSITIVE)(0.003),
  lagAngle = schema.default(POSITIVE)(0.005),
}
-- Speed-based gain, which applies while the hand's pointer drives a session: the gain at and below the slow speeds, the
-- speeds in metres per second and turns in radians per second, and the fraction of the motion beyond the fast speeds
-- that returns the offset.
local GAIN = schema.object {
  enabled = schema.default(schema.boolean())(true),
  minimum = schema.default(FRACTION)(0.4),
  slowSpeed = schema.default(NONNEGATIVE)(0.02),
  fastSpeed = schema.default(POSITIVE)(0.3),
  slowTurn = schema.default(NONNEGATIVE)(0.05),
  fastTurn = schema.default(POSITIVE)(0.6),
  convergence = schema.default(FRACTION)(1),
}
-- The fraction of full gain that applies while the precision modifier is held.
local PRECISION = schema.object {
  fraction = schema.default(schema.number { positive = true, maximum = 1 })(0.25),
}
-- When a controller counts as put down, so that its ray stands down until it is picked up: the seconds it stays within
-- the still bounds with no control touched, and the bounds that it must leave to wake, in metres and radians.
local REST = schema.object {
  enabled = schema.default(schema.boolean())(true),
  after = schema.default(POSITIVE)(3),
  stillDistance = schema.default(POSITIVE)(0.003),
  stillAngle = schema.default(POSITIVE)(0.01),
  wakeDistance = schema.default(POSITIVE)(0.01),
  wakeAngle = schema.default(POSITIVE)(0.05),
}
local function defaultCallback<F>(callback: F): schema.Schema<F?, F>
  return schema.default(schema.callback(callback))(callback)
end
type ConfigurationShape<R, D, S> = {
  style: schema.Schema<schema.Input<typeof(STYLE)>?, schema.Output<typeof(STYLE)>>,
  filter: schema.Schema<schema.Input<typeof(FILTER)>?, schema.Output<typeof(FILTER)>>,
  gain: schema.Schema<schema.Input<typeof(GAIN)>?, schema.Output<typeof(GAIN)>>,
  precision: schema.Schema<schema.Input<typeof(PRECISION)>?, schema.Output<typeof(PRECISION)>>,
  rest: schema.Schema<schema.Input<typeof(REST)>?, schema.Output<typeof(REST)>>,
  easeOut: schema.Schema<number?, number>,
  resetAfter: schema.Schema<number?, number>,
  triggerLock: schema.Schema<schema.Input<typeof(triggerLock.schema)>?, schema.Output<typeof(triggerLock.schema)>>,
  buttons: schema.Schema<{ schema.Input<typeof(MAPPING)> }?, { read [number]: schema.Output<typeof(MAPPING)> }>,
  faceButtons: schema.Schema<schema.Input<typeof(FACE_BUTTONS)>?, schema.Output<typeof(FACE_BUTTONS)>>,
  overlayBeam: schema.Schema<visibility.Mode?, visibility.Mode>,
  fadeOut: schema.Schema<number?, number>,
  readInput: schema.Schema<R?, R>,
  draw: schema.Schema<D?, D>,
  stages: schema.Schema<S?, S>,
}
local function configuration<R, D, S>(
  reader: R,
  drawing: D,
  staging: S
): schema.Schema<
  schema.ObjectInput<ConfigurationShape<R, D, S>>,
  schema.ObjectOutput<ConfigurationShape<R, D, S>>
>
  return schema.object {
    style = schema.default(STYLE)(STYLE.parse {}),
    filter = schema.default(FILTER)(FILTER.parse {}),
    gain = schema.default(GAIN)(GAIN.parse {}),
    precision = schema.default(PRECISION)(PRECISION.parse {}),
    rest = schema.default(REST)(REST.parse {}),
    -- Seconds over which the offset that the precision modifier or a session leaves between a ray and its interactor
    -- eases away once neither holds it.
    easeOut = schema.default(NONNEGATIVE)(0.25),
    -- Seconds between samples after which the pipeline starts again and the trigger lock releases.
    resetAfter = schema.default(POSITIVE)(0.2),
    triggerLock = schema.default(triggerLock.schema)(triggerLock.schema.parse {}),
    buttons = schema.default(schema.array(MAPPING)) { { control = 'trigger', button = 'left' } },
    faceButtons = schema.default(FACE_BUTTONS) { lower = { 'x', 'a' }, upper = { 'y', 'b' } },
    -- Over another application's scene, 'engaged' draws a beam only while it hovers a surface, holds a grab, or holds
    -- a button, and 'always' draws it whenever its hand is tracked.
    overlayBeam = schema.default(OVERLAY_BEAM) 'engaged',
    -- Seconds a beam takes to fade out once it stops being drawn.
    fadeOut = schema.default(NONNEGATIVE)(0.15),
    readInput = defaultCallback(reader),
    draw = defaultCallback(drawing),
    -- Answers a hand's gain pipeline stages from the default ones, so a configuration replaces or leaves out a stage.
    stages = defaultCallback(staging),
  }
end
local SCHEMA = configuration<<ReadInput, Draw, StagesHook>>(readInput, drawLaser, defaultStages)

export type Config = schema.Input<typeof(SCHEMA)>
export type Settings = schema.Output<typeof(SCHEMA)>

-- The stages that the filter, gain, and precision options configure. Each laser receives its own filter.
local function baseStages(settings: Settings): StagesBase
  return function(_hand: contracts.Hand): Stages
    return {
      filter = if settings.filter.enabled then gain.filter(settings.filter) else nil,
      gain = if settings.gain.enabled then gain.speed(settings.gain) else nil,
      precision = gain.precision(settings.precision),
    }
  end
end

-- Saved settings from before the gain pipeline name the filter `aim`, with `angularBeta` for the rotation beta and the
-- gap after which the pipeline starts again. A saved `aim` that is not a table never applied, so it stays as it is.
local function migrateSaved(saved: { [string]: unknown }): { [string]: unknown }?
  local old = saved.aim
  if type(old) ~= 'table' then
    return nil
  end
  local fields = old :: { [string]: unknown }
  local migrated = table.clone(saved)
  migrated.aim = nil
  if migrated.filter == nil then
    local filter: { [string]: unknown } = {}
    for _, name in { 'enabled', 'minCutoff', 'derivativeCutoff', 'positionBeta' } do
      filter[name] = fields[name]
    end
    filter.rotationBeta = fields.angularBeta
    if next(filter) ~= nil then
      migrated.filter = filter
    end
  end
  if migrated.resetAfter == nil then
    migrated.resetAfter = fields.resetAfter
  end
  return migrated
end

return { schema = SCHEMA, baseStages = baseStages, migrateSaved = migrateSaved }
