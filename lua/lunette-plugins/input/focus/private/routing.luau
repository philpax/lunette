-- What a source reads from the focus service that made it.
local lunette = require '@lunette'
local contract = require '@lunette-contracts/focus'

local routing = {}

-- The route at one moment. A later snapshot with another revision is another route.
export type Snapshot = {
  read handle: contract.TargetHandle?,
  read target: contract.Target?,
  read revision: number,
  read owner: contract.Owner?,
}

-- Seconds before a held key repeats, and repeats per second after.
export type Repeat = { read delay: number, read rate: number }

export type Routing = {
  read snapshot: () -> Snapshot,
  read keymapSeat: () -> lunette.Seat?,
  read dispose: () -> (),
  -- Why the service takes no delivery now, or nil.
  read blocked: () -> contract.Result?,
  -- Tells the service that a source starts or ends releasing native state, during which no route changes.
  read cleanup: ((boolean) -> ())?,
  read repeating: Repeat,
}

return routing
