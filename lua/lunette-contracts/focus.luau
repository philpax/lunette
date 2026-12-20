-- One current keyboard route is distinct from native per-seat focus. Disposal never restores an older route.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local inspection = require '@lunette-contracts/inspection'
local keys = require '@lunette-contracts/keys'

local focus = {}

export type Owner = plugin.Owner

-- A virtual source may translate a key to text; a physical source never does.
export type SourceMode = 'virtual' | 'physical'

-- Keys are evdev activations. A held key that repeats reaches a local receiver again with isRepeat set. Committed UTF-8
-- text is a separate operation.
export type KeyEvent = {
  read code: number,
  read modifiers: { read [number]: lunette.ModifierName },
  read source: SourceMode,
  read isRepeat: boolean,
}

export type Receiver = {
  read key: (KeyEvent) -> boolean,
  read text: (string) -> boolean,
  read onFocus: ((Change) -> ())?,
  read onBlur: ((Change) -> ())?,
}

export type Target =
  { read kind: 'native', read seat: lunette.Seat?, read sink: lunette.Sink }
  | { read kind: 'local', read receiver: Receiver, read keymapSeat: lunette.Seat?, read wantsKeyboard: boolean }

export type TargetHandle = {
  read dead: boolean,
  read focus: (TargetHandle) -> boolean,
  read blur: (TargetHandle) -> boolean,
  read destroy: (TargetHandle) -> boolean,
}

-- Notifications carry live identity and revision directly. Inspection never executes receiver callbacks.
export type Change = {
  read target: TargetHandle?,
  read revision: number,
  read kind: 'none' | 'native' | 'local',
  read wantsKeyboard: boolean,
}

export type Listener = { read run: (Change) -> () }

export type Activation = {
  read code: number,
  read modifiers: { read [number]: lunette.ModifierName }?,
  read isRepeat: boolean?,
  read batch: number?,
  read physicalModifiers: keys.PhysicalModifiers?,
}

export type Result =
  { read kind: 'consumed' }
  | { read kind: 'unhandled' }
  | { read kind: 'failed', read message: string }
  | { read kind: 'refused', read message: string }

export type SourceOptions = {
  read mode: SourceMode?,
}

export type Source = {
  read dead: boolean,
  -- Sends a complete press and release.
  read key: (Source, Activation) -> Result,
  -- Holds a key down until `release`, a reset, a route change, or the source's next operation. A native receiver
  -- repeats it from its seat's repeat values; the source repeats it to a local receiver. Only a virtual source holds
  -- keys.
  read press: (Source, Activation) -> Result,
  -- Releases the held key with the code. A key that is not held is unhandled.
  read release: (Source, number) -> Result,
  read text: (Source, string, number?) -> Result,
  read keymapSeat: (Source) -> lunette.Seat?,
  read beginBatch: (Source, number) -> (),
  read reset: (Source) -> boolean,
  read destroy: (Source) -> boolean,
}

export type Service = {
  read inspect: (Service) -> inspection.Snapshot,
  read register: (Service, Owner, Target) -> TargetHandle,
  read focused: (Service) -> TargetHandle?,
  -- The sink that the focused target routes to while a native target holds focus, and nil while a local target or
  -- nothing does, so a consumer can tell which window or monitor panel holds keyboard focus.
  read focusedSink: (Service) -> lunette.Sink?,
  read onChanged: (Service, Owner, Listener) -> plugin.Effect,
  read newSource: (Service, Owner, SourceOptions?) -> Source,
}

-- Two native targets name the same route when their seats and sinks match. An omitted seat is the default seat.
function focus.sameNative(first: Target, second: Target): boolean
  if first.kind ~= 'native' or second.kind ~= 'native' then
    return false
  end
  return (first.seat or lunette.defaultSeat()) == (second.seat or lunette.defaultSeat()) and first.sink == second.sink
end

export type Capability = plugin.Capability<Service>
focus.capability = plugin.capability<<Service>> { name = 'lunette/focus', version = 4 }

return focus
