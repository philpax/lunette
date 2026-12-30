-- Handlers run by phase, order, and registration. A key or text handler that returns true consumes the event. The repeats
-- and the text of a key follow its press, as docs/input.md#frame-dispatch states.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local keys = require '@lunette-contracts/keys'

local frame = {}

export type Owner = plugin.Owner
export type UpdatePhase = 'input' | 'scene' | 'pointing' | 'overlay'
export type DrawPhase = UpdatePhase | 'feedback'
export type InputPhase = 'binding' | 'delivery'

-- Where a key, text, or mouse event came from: the desktop window while it has input, or host input capture while
-- capture is active. Both pass through the same phases and handlers.
export type InputSource = 'window' | 'capture'

-- What lovr.keypressed reports, translated once for every handler. `isRepeat` is LÖVR's isrepeat, renamed because
-- `repeat` is reserved.
export type HostKeyEvent = {
  -- LÖVR's name for the key. A captured key that LÖVR does not name has its evdev code instead, as `evdev:99`.
  read key: KeyCode,
  read scancode: number,
  read isRepeat: boolean,
  -- The evdev code of the key, or nil for a LÖVR key with no evdev name.
  read code: number?,
  -- From the host snapshot when there is one, otherwise from the keys held now.
  read modifiers: { read [number]: lunette.ModifierName },
  -- Nil means the backend cannot report modifiers at the host event boundary.
  read physicalModifiers: keys.PhysicalModifiers?,
  read source: InputSource,
}

-- What lovr.keyreleased reports. `ended` marks a key that is let go because its source stopped reaching lunette, as when
-- host input capture ends, rather than because the user released it.
export type HostKeyRelease = {
  read key: KeyCode,
  read code: number?,
  read source: InputSource,
  read ended: boolean,
}

-- What lovr.textinput reports: the text, its first code point, and the modifiers held now. Captured text comes from
-- the session keymap, because captured keys pass through no host input method.
export type HostTextEvent = {
  read text: string,
  read code: number,
  read modifiers: { read [number]: lunette.ModifierName },
  read source: InputSource,
}

export type UpdateHandler = {
  read phase: UpdatePhase,
  read order: number?,
  read run: (number) -> (),
}

-- Preparatory passes run in list order before the main draw Pass. Nil and an empty list add no passes.
export type DrawPasses = { read [number]: Pass }
export type DrawRun = ((Pass) -> ()) | ((Pass) -> DrawPasses?)

export type DrawHandler = {
  read phase: DrawPhase,
  read order: number?,
  read run: DrawRun,
}

export type KeyHandler = {
  read phase: InputPhase?,
  read order: number?,
  read run: (HostKeyEvent) -> boolean?,
}

export type KeyReleaseHandler = {
  read phase: InputPhase?,
  read order: number?,
  read run: (HostKeyRelease) -> (),
}

-- Runs before a key that the user pressed or released counts as held or let go, and before any handler hears it. A plugin
-- that keeps mouse input until the next update delivers it here, so that input reaches its target under the modifiers
-- that were held with it, however many events one frame brings.
export type BeforeKeyHandler = {
  read run: () -> (),
}

export type TextHandler = {
  read phase: InputPhase?,
  read order: number?,
  read run: (HostTextEvent) -> boolean?,
}

-- What LÖVR's mouse callbacks report. From the desktop window, positions and movement are window pixels with y
-- downward. From host input capture, movement is the mouse's relative motion in device units with y downward, and the
-- position is that motion summed since capture started, which no window bounds. `button` is LÖVR's number: 1 is
-- primary, 2 secondary, 3 middle, and captured side buttons follow from 4. Wheel deltas are detents, positive rightward
-- and upward.
export type HostMouseEvent =
  { read kind: 'move', read x: number, read y: number, read dx: number, read dy: number, read source: InputSource }
  | { read kind: 'press', read x: number, read y: number, read button: number, read source: InputSource }
  | { read kind: 'release', read x: number, read y: number, read button: number, read source: InputSource }
  | { read kind: 'wheel', read dx: number, read dy: number, read source: InputSource }

-- A mouse handler that returns true consumes the event. The delivery phase is the default, so the bindings broker, in the
-- binding phase, has decided whose gesture an event is before any other handler reads it.
export type MouseHandler = {
  read phase: InputPhase?,
  read order: number?,
  read run: ((HostMouseEvent) -> ()) | ((HostMouseEvent) -> boolean?),
}

-- Simulate handlers run in registration order from `lovr.simulate`, which LÖVR calls each frame before the update
-- while the headset has no session, to drive the head and hands from the desktop window. While no simulate handler is
-- registered, LÖVR's own simulator runs.
export type SimulateHandler = {
  read run: (number) -> (),
}

export type QuitHandler = {
  read run: () -> (),
}

-- Recenter handlers run in registration order from `lovr.recenter`, which LÖVR calls after the runtime reports that
-- its reference space origin changed, whether lunette or the runtime itself moved it.
export type RecenterHandler = {
  read run: () -> (),
}

local inspection = require '@lunette-contracts/inspection'

export type Service = {
  read inspect: (Service) -> inspection.Snapshot,
  -- Runs the delivery handlers for a key press that a binding handler consumed, and answers whether one consumed it. A
  -- broker forwards a withheld modifier this way. A press forwards once, only while its key is held or its release is
  -- being dispatched, and a press that no binding handler consumed forwards nothing and answers false.
  read forwardKey: (Service, HostKeyEvent) -> boolean,
  -- Whether a key is held in the desktop window or through host input capture. LÖVR's key state reports only the
  -- window's keys.
  read isKeyDown: (Service, KeyCode) -> boolean,
  -- Whether the dispatched events show a key other than a modifier held, from either source.
  read isTyping: (Service) -> boolean,
  -- The evdev codes of the modifier keys that the source's dispatched events show held, in press order. The events
  -- decide rather than the key state, which can already show a later release.
  read heldModifiers: (Service, InputSource) -> { number },
  read onUpdate: (Service, Owner, UpdateHandler) -> plugin.Effect,
  read onDraw: (Service, Owner, DrawHandler) -> plugin.Effect,
  read onKey: (Service, Owner, KeyHandler) -> plugin.Effect,
  -- Every release handler hears every release, in phase order, whoever took the press.
  read onKeyRelease: (Service, Owner, KeyReleaseHandler) -> plugin.Effect,
  read onBeforeKey: (Service, Owner, BeforeKeyHandler) -> plugin.Effect,
  read onText: (Service, Owner, TextHandler) -> plugin.Effect,
  read onMouse: (Service, Owner, MouseHandler) -> plugin.Effect,
  read onSimulate: (Service, Owner, SimulateHandler) -> plugin.Effect,
  read onQuit: (Service, Owner, QuitHandler) -> plugin.Effect,
  read onRecenter: (Service, Owner, RecenterHandler) -> plugin.Effect,
}

export type Capability = plugin.Capability<Service>

-- Pointing updates resolve hits after the scene and before overlay reactions.
frame.UPDATE_PHASES = table.freeze { 'input', 'scene', 'pointing', 'overlay' } :: { UpdatePhase }

-- Feedback draws beams and landing indicators after all scene and overlay UI.
frame.DRAW_PHASES = table.freeze { 'input', 'scene', 'pointing', 'overlay', 'feedback' } :: { DrawPhase }

-- The key and text phases in the order they run.
frame.INPUT_PHASES = table.freeze { 'binding', 'delivery' } :: { InputPhase }

frame.capability = plugin.capability<<Service>> { name = 'lunette/frame', version = 10 }

return frame
