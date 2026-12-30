-- A laser owns a pointer and, unless one is supplied, a native seat, so `attach` takes an owner. `attach` raises
-- when another owner holds a hand.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local vocabulary = require '@lunette-contracts/vocabulary'

local laser = {}

export type Owner = plugin.Owner
export type Hand = 'left' | 'right'
-- A face-button role, which the laser's configuration maps to the buttons of a controller profile.
export type FaceButton = 'lower' | 'upper'
export type Input = interaction.Input
export type Surface = vocabulary.Surface
export type PointerEvent = vocabulary.PointerEvent
export type Color = { read [number]: number }

export type StyleOverride = {
  read length: number?,
  read color: Color?,
  read hoverColor: Color?,
  read cursorRadius: number?,
  read hapticStrength: number?,
  read hapticDuration: number?,
}

-- Trigger pressure is a fraction; unlockAngle is in radians, and unlockDistance is in metres.
export type TriggerLock = {
  read enabled: boolean,
  read threshold: number,
  read unlockAngle: number,
  read unlockDistance: number,
}
export type TriggerLockOverride = {
  read enabled: boolean?,
  read threshold: number?,
  read unlockAngle: number?,
  read unlockDistance: number?,
}

export type Options = {
  read triggerLock: TriggerLockOverride?,
  read seat: lunette.Seat?,
  read name: string?,
  read readInput: ((Hand) -> Input?)?,
  read tuning: interaction.TuningOverride?,
  read style: StyleOverride?,
}

export type Laser = {
  read hand: Hand,
  -- The pointer of the hand's interactor now: the controller's ray, or the pinch ray of a tracked hand that has no
  -- controller. It changes when the hand changes between them, so a reader takes it again each frame.
  read pointer: interaction.Pointer,
  read dead: boolean,
  read destroy: (Laser) -> boolean,
}

local inspection = require '@lunette-contracts/inspection'

export type Service = {
  read inspect: (Service) -> inspection.Snapshot,
  -- Answers a laser for each hand, left first: the owner's own, or a new one for a free hand.
  read attach: (Service, Owner, Options?) -> { Laser },
  read update: (Service, { read [number]: Surface }) -> (),
  read draw: (Service, Pass) -> (),
  -- The pointer of the hand's laser now, whichever owner holds it, or nil while the hand has no laser.
  read pointer: (Service, Hand) -> interaction.Pointer?,
  -- Whether the hand's face button of the role is down now, through the configured profile buttons. Tracking is not
  -- consulted, so a hold that spans a tracking loss stays one hold.
  read faceButton: (Service, Hand, FaceButton) -> boolean,
  -- The fraction of full gain that the held precision modifier leaves both hands' rays, or nil while it is not held. A
  -- mechanism slows an axis that the rays do not carry, such as the thumbstick's, by the same fraction.
  read precision: (Service) -> number?,
}

export type Capability = plugin.Capability<Service>

local capability = plugin.capability<<Service>> { name = 'lunette/laser', version = 7 }

laser.capability = capability

return laser
