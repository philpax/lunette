-- One current keyboard route is distinct from native per-seat focus. Disposal never restores an older route.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local vocabulary = require '@lunette-contracts/vocabulary'
local inspection = require '@lunette-contracts/inspection'

local focus = {}

export type Owner = plugin.Owner

-- Where a key came from: a virtual source, such as the virtual keyboard, or the physical keyboard.
export type SourceKind = 'virtual' | 'physical'

-- Keys are evdev activations. A held key that repeats reaches a local receiver again with isRepeat set. Committed UTF-8
-- text is a separate operation.
export type KeyEvent = {
  read code: number,
  read modifiers: { read [number]: lunette.ModifierName },
  read source: SourceKind,
  read isRepeat: boolean,
}

export type Receiver = {
  read key: (KeyEvent) -> boolean,
  read text: (string) -> boolean,
  read onFocus: ((Change) -> ())?,
  read onBlur: ((Change) -> ())?,
}

export type NativeTarget = { read kind: 'native', read seat: lunette.Seat?, read sink: lunette.Sink }
export type LocalTarget = {
  read kind: 'local',
  read receiver: Receiver,
  read keymapSeat: lunette.Seat?,
  -- Whether the virtual keyboard shows while the target holds focus. Keys reach the target either way.
  read wantsKeyboard: boolean,
  -- The surface that shows the receiver, so a consumer can mark which panel holds keyboard focus.
  read surface: vocabulary.Surface?,
}
export type Target = NativeTarget | LocalTarget

export type TargetHandle = {
  read dead: boolean,
  -- Whether a pointer that moved away took focus from the target, which keeps what the user left there. It ends when the
  -- target takes focus again or blurs, and when another target takes focus in any other way than `follow`.
  read suspended: boolean,
  read focus: (TargetHandle) -> boolean,
  -- Takes focus because a pointer moved onto the target. The local receiver that held focus is suspended and hears no
  -- blur, and a suspended receiver that takes focus back hears no focus.
  read follow: (TargetHandle) -> boolean,
  read blur: (TargetHandle) -> boolean,
  read destroy: (TargetHandle) -> boolean,
}

-- Notifications carry live identity and revision directly. Inspection never executes receiver callbacks.
export type Change = {
  read target: TargetHandle?,
  read revision: number,
  read kind: 'none' | 'native' | 'local',
  read wantsKeyboard: boolean,
  -- The target that was suspended last and wants the virtual keyboard, which therefore stays while the target waits.
  read suspended: TargetHandle?,
}

export type Listener = { read run: (Change) -> () }

-- One stroke of a virtual source, with the modifiers it is typed with.
export type Activation = {
  read code: number,
  read modifiers: { read [number]: lunette.ModifierName }?,
  read isRepeat: boolean?,
}

-- One press or repeat of a physical key, with the modifiers and the locks that the host event reports.
export type PhysicalKey = {
  read code: number,
  read modifiers: { read [number]: lunette.ModifierName },
  read isRepeat: boolean,
}

export type Result =
  { read kind: 'consumed' }
  | { read kind: 'unhandled' }
  | { read kind: 'failed', read message: string }
  | { read kind: 'refused', read message: string }

-- Types on the focused target with keys that no physical keyboard holds. It translates a key to text for a local receiver
-- that declines the key.
export type Source = {
  read dead: boolean,
  -- Sends a complete press and release.
  read key: (Source, Activation) -> Result,
  -- Holds a key down until `release`, a reset, a route change, or the source's next operation. A native receiver
  -- repeats it from its seat's repeat values; the source repeats it to a local receiver.
  read press: (Source, Activation) -> Result,
  -- Releases the held key with the code. A key that is not held is unhandled.
  read release: (Source, number) -> Result,
  read text: (Source, string) -> Result,
  read keymapSeat: (Source) -> lunette.Seat?,
  read reset: (Source) -> boolean,
  read destroy: (Source) -> boolean,
}

-- Carries the physical keyboard to the focused target. A native target receives each key as a press that lasts until its
-- release, a reset, or a route change, and the source then releases it on the sink that received the press. A local
-- receiver gets the key, its repeats, and the committed text.
export type PhysicalSource = {
  read dead: boolean,
  -- Before any key other than a modifier reaches a native target, the source presses the modifiers held then on it. A
  -- repeat reaches only the local receiver that received the press, because a native target repeats keys itself.
  read press: (PhysicalSource, PhysicalKey) -> Result,
  -- Answers whether the source held the key down on a sink.
  read release: (PhysicalSource, number) -> boolean,
  -- Delivers committed text to a local receiver. It is unhandled when the receiver took the key that typed it, when the
  -- route changed since, or when a native target holds focus, because the target composes text from the keys itself.
  read text: (PhysicalSource, string) -> Result,
  -- Ends the claim that the latest key has on the text that follows, as an update does, so that text without a key,
  -- such as an input method's, reaches the current route.
  read settle: (PhysicalSource) -> (),
  read reset: (PhysicalSource) -> boolean,
  read destroy: (PhysicalSource) -> boolean,
}

export type PhysicalOptions = {
  -- The evdev codes of the modifier keys that the user holds now and that a sink of the domain may receive, in press
  -- order.
  read modifiers: ('window' | 'host') -> { read [number]: number },
}

export type Service = {
  read inspect: (Service) -> inspection.Snapshot,
  read register: (Service, Owner, Target) -> TargetHandle,
  read focused: (Service) -> TargetHandle?,
  -- The sink that the focused target routes to while a native target holds focus, and nil while a local target or
  -- nothing does, so a consumer can tell which window or monitor panel holds keyboard focus.
  read focusedSink: (Service) -> lunette.Sink?,
  -- The surface of the focused local target, and nil while a native target or nothing holds focus.
  read focusedSurface: (Service) -> vocabulary.Surface?,
  read onChanged: (Service, Owner, Listener) -> plugin.Effect,
  read newSource: (Service, Owner) -> Source,
  read newPhysicalSource: (Service, Owner, PhysicalOptions) -> PhysicalSource,
  -- Presses the modifiers that the user holds on a sink that is about to receive a physical mouse button or wheel, so
  -- that Ctrl+click and Super+drag reach it whole. A host sink takes them wherever keyboard focus is; a window sink
  -- takes them only while it holds focus, because its seat sends keys to the focused window alone.
  read leadModifiers: (Service, lunette.Sink) -> (),
}

-- Two native targets name the same route when their seats and sinks match. An omitted seat is the default seat.
function focus.sameNative(first: Target, second: Target): boolean
  if first.kind ~= 'native' or second.kind ~= 'native' then
    return false
  end
  return (first.seat or lunette.defaultSeat()) == (second.seat or lunette.defaultSeat()) and first.sink == second.sink
end

export type Capability = plugin.Capability<Service>
focus.capability = plugin.capability<<Service>> { name = 'lunette/focus', version = 6 }

return focus
