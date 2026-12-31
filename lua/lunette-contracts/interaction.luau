-- Owner-scoped pointers and manipulation sessions. A provider emits a drop through lunette/drops when a session commits,
-- because pose memory and the arrangement save hear drops only there.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local frame = require '@lunette-contracts/frame'
local vocabulary = require '@lunette-contracts/vocabulary'

local interaction = {}

export type Owner = plugin.Owner
export type Tuning = vocabulary.Tuning
export type TuningOverride = {
  read reach: number?,
  read grabDeadZone: number?,
  read scrollScale: number?,
  -- An overridden `scrollScale` by default.
  read toolkitScrollScale: number?,
  read scrollDeadZone: number?,
  read reachScale: number?,
  read reachMinimum: number?,
  read reachMaximum: number?,
  read resizeMinimum: number?,
}
export type Input = vocabulary.Input
export type Surface = vocabulary.Surface
export type Pointer = vocabulary.Pointer
export type PointerEvent = vocabulary.PointerEvent
export type CancelReason = vocabulary.CancelReason
export type InteractorKind = vocabulary.InteractorKind
export type Component = vocabulary.Component
export type ContentSize = vocabulary.ContentSize
export type Curvature = vocabulary.Curvature
export type TargetState = vocabulary.TargetState
export type Target = vocabulary.Target
export type SessionCancelReason = vocabulary.SessionCancelReason
export type Constraint = vocabulary.Constraint
export type Freedom = vocabulary.Freedom
export type Subspace = vocabulary.Subspace
export type Session = vocabulary.Session
export type ResizeEdges = vocabulary.ResizeEdges
export type Anchor = vocabulary.Anchor

export type ButtonState = vocabulary.ButtonState
export type Haptic = vocabulary.Haptic

-- Pointer:vibrate answers false for a pointer made without `vibrate`. The kind defaults to a controller. `resting`
-- answers the surface under a pointer that shows no hover, such as a mouse cursor hidden while it is idle, and the
-- point on the surface. A fresh query asks it to pick from current geometry even while the pointer shows hover.
export type PointerOptions = {
  read kind: InteractorKind?,
  read seat: lunette.Seat?,
  read tuning: TuningOverride?,
  read vibrate: ((Haptic) -> boolean)?,
  read resting: ((fresh: boolean?) -> (Surface?, number?, number?))?,
}

local inspection = require '@lunette-contracts/inspection'

export type Hand = 'left' | 'right'

-- Runs when any pointer's button goes down, with the surface it pressed, or nil for a press on nothing or on a
-- window's client. An overlay closes on an outside press through it.
export type PressObserver = { read run: (Surface?) -> () }

-- A pointer's ray in runtime space, and the depth of its cursor along it where it has one.
export type Aim = { read origin: vector, read direction: vector, read depth: number? }

-- What lies under a pointer: the surface, the panel that it stands for, which is another surface where a titlebar, a
-- frame, or a gizmo directs its grab to its panel, and whether the point is on the panel's frame or on content.
export type Under = {
  read surface: Surface,
  read panel: Surface,
  read part: 'frame' | 'content',
  -- The class of the point, by which bindings tell surfaces apart.
  read class: 'content' | 'titlebar' | 'frame-edge' | 'handle',
}

-- Runs when the user has moved a pointer, once an update has found what lies under it, which is nil over empty space.
-- While a button is held or a session is live, the motion counts once that ends.
export type MotionObserver = { read run: (Pointer, Under?) -> () }

-- Owns the primary press until release, cancellation, or the handler returns false.
export type PrimaryTrack = (Input) -> boolean

-- A grip, primary, or secondary press, or a scroll beyond the pointer's scroll dead zone, of a pointer without a
-- session on the surface it hits, before the press or the scroll reaches the surface. The scroll is the input's
-- `scrollX` and `scrollY`. `offered` answers whether a surface is offered to the pointer this frame.
export type Edge = {
  read surface: Surface,
  read x: number?,
  read y: number?,
  read distance: number?,
  read grip: boolean,
  read primary: boolean,
  read secondary: boolean,
  read scroll: boolean,
  read offered: (Surface) -> boolean,
  -- Withholds the edge from the remaining observers and the surface. A consumed scroll scrolls nothing. Until a consumed
  -- press is released, the pointer hovers and does nothing else, so no part of the gesture reaches the content.
  read consume: () -> (),
  -- Consumes the primary edge and gives subsequent pointer samples to the observer while its owner lives.
  read trackPrimary: (PrimaryTrack) -> (),
  -- Withholds the edge from the surface as `consume` does, and leaves it to the remaining observers. The function runs
  -- when none of them takes it, so a mechanism that cannot act on its own gesture reports that there.
  read claim: (() -> ()) -> (),
}

-- What a pointer pressed or scrolled where it hit no surface.
export type Miss = {
  read consume: () -> (),
  read trackPrimary: (PrimaryTrack) -> (),
  read grip: boolean,
  read primary: boolean,
  read secondary: boolean,
  read scroll: boolean,
}

-- Observers run in the composition order of their owners' entries, then in registration order. A pointer that an
-- observer attaches to a session skips the remaining observers and delivers nothing for the frame. An observer that
-- raises is reported, and the edge reaches the remaining observers and then the surface.
export type EdgeObserver = {
  read run: (Pointer, Input, Edge) -> (),
  -- Hears a press or a scroll over empty space.
  read miss: ((Pointer, Input, Miss) -> ())?,
}

-- What a gesture or a chord would have done, and the target that it would have acted on, or nil when it found none.
export type RefusedAction = 'move' | 'rotate' | 'scale' | 'adjust'
export type Refusal = { read action: RefusedAction, read target: Target? }

-- A motion proposal passes every stage, and an exact one, such as a typed value, skips the registered assists. A
-- restore skips every stage and passes only the target's limits; it is reserved for undo, redo, the revert of a
-- cancellation, and the face action, which each apply an exact state the user already chose.
export type ProposalKind = 'motion' | 'exact' | 'restore'

-- A constraint applies to every proposal that passes the registered stages, and an assist only to motion proposals.
-- An assist acts within the session's `subspace`, and the session's own constraints run again after each assist, so an
-- assist stays within them. A stage that raises or answers something other than a state is reported and skipped for
-- that proposal.
export type StageKind = 'constraint' | 'assist'
export type Stage = {
  read kind: StageKind,
  read run: (Session, TargetState) -> TargetState,
}

-- A commit names the components whose value it changed, with their values at the start and at the commit. The values
-- include a width given with a changed content size, whether or not the width changed.
export type Ending =
  {
    read kind: 'commit',
    read before: TargetState,
    read after: TargetState,
    read changed: { read [number]: Component },
  }
  | { read kind: 'cancel', read reason: SessionCancelReason }

-- A session's phases, which a layout reads to offer slots and to decide membership. A hover follows each proposal that
-- a session applies, with the state its target took. A drop follows a commit, with the target's state then, at the drop
-- that lunette/drops publishes, so a commit that waits for its client drops once the client answers. A cancelled
-- session publishes no drop, and its `live` answers false once it ends. A group commit drops each remaining member.
export type Phase =
  { read kind: 'hover', read session: Session, read state: TargetState }
  | { read kind: 'drop', read target: Target, read state: TargetState }

export type PhaseObserver = { read run: (Phase) -> () }

-- The handle that `begin` answers to the session's owner, and the only way to change the session. `session` is the
-- read-only view that `sessionOf` and `Pointer.session` answer to every plugin.
export type SessionControl = {
  read session: Session,
  -- Constrains and applies a proposal, and answers a copy of the state the target took. A proposal made while
  -- another of the same session runs raises.
  read propose: (SessionControl, TargetState, ProposalKind?) -> TargetState,
  -- Attaches a live pointer of the session's kind that has no session, and cancels its gestures.
  read attach: (SessionControl, Pointer) -> boolean,
  -- A session whose last interactor detaches stays live until its owner commits or cancels it.
  read detach: (SessionControl, Pointer) -> boolean,
  read setConstraints: (SessionControl, { read [number]: Constraint }) -> (),
  -- Holds a coalescing session open while `held` is true, so its coalescing interval does not run, and runs the
  -- interval afresh from the moment it is let go. A mechanism holds its session open while the input that steps it
  -- stays held, such as a nudge key whose repeats step it. A session that does not coalesce ignores it.
  read holdOpen: (SessionControl, boolean) -> (),
  read commit: (SessionControl) -> boolean,
  read cancel: (SessionControl, SessionCancelReason) -> boolean,
}

-- Every callback runs under a protected call, which reports what it raises.
export type SessionRequest = {
  read target: Target,
  -- The first interactor, which the session attaches as `attach` does.
  read interactor: Pointer?,
  read constraints: { read [number]: Constraint }?,
  -- Receives each update of an attached pointer in place of picking and delivery, with the surfaces offered to it.
  read onInput: ((SessionControl, Pointer, Input, { read [number]: Surface }) -> ())?,
  -- Runs when the service detaches an interactor while others remain, such as on tracking loss, so the mechanism
  -- rebases on the rest.
  read onDetached: ((SessionControl, Pointer) -> ())?,
  -- Runs once after the session ends, while the owner that began it lives.
  read onEnded: ((SessionControl, Ending) -> ())?,
  -- Requests key routing, which a session whose first interactor is the mouse holds whatever this says. The service
  -- refuses the session while another session holds key routing, after committing that session when it coalesces.
  read keyRouting: boolean?,
  -- Receive each key press and text event while the session holds key routing, except Escape, which cancels the session
  -- with the user reason. The session consumes every one, whether or not it handles it.
  read onKey: ((SessionControl, frame.HostKeyEvent) -> ())?,
  read onText: ((SessionControl, frame.HostTextEvent) -> ())?,
  -- Coalesces steps: the session commits once the coalescing interval passes without a proposal, and a request for
  -- another session on its target, for key routing while it holds key routing, or for an undo or a redo commits it
  -- first. While it holds key routing, a press of a key other than a modifier commits it, and the press then follows
  -- the normal routing order.
  read coalesce: boolean?,
  -- The edges that a resize or a scale drag moves, such as a frame handle's, which the session exposes to assists. A
  -- proposal of a size without a pose keeps the opposite edges where the session's start has them.
  read edges: ResizeEdges?,
  -- The modifier held at the press that chose this session, which the session exposes.
  read chosenBy: lunette.ModifierName?,
  -- Answers whether a key press goes on to the bindings broker, which then takes the key's repeats and its release too.
  -- A session without it consumes every press.
  read passKey: ((SessionControl, frame.HostKeyEvent) -> boolean)?,
  -- The coalescing key of the session's history entry, under which its owner can record a further change from `onEnded`,
  -- so that one undo reverts both.
  read historyKey: string?,
}

export type Service = {
  read inspect: (Service) -> inspection.Snapshot,
  read newPointer: (Service, Owner, PointerOptions?) -> Pointer,
  -- Near beats far: a near interactor, such as a fingertip hovering a panel, reports its hand as near, and the same
  -- hand's idle ray stands down until no owner reports it. A report ends when its owner does.
  read reportNear: (Service, Owner, Hand, boolean) -> (),
  read isNear: (Service, Hand) -> boolean,
  -- Holds the host desktop's one cursor while the effect lives. A pointer that hovers a host sink then sends it no
  -- position, so it does not pull the cursor away from raw relative motion. A pointer with a button down still does, so
  -- its press lands where it points.
  read holdHostCursor: (Service, Owner) -> plugin.Effect,
  -- Whether a live pointer hovers the surface.
  read hovered: (Service, Surface) -> boolean,
  -- What lies under a live pointer of the kind, whether it hovers there or rests there hidden, the earliest made such
  -- pointer first, or nil. A fresh query uses the pointer's own hit query where available instead of its cached hover.
  read under: (Service, InteractorKind, fresh: boolean?) -> Under?,
  -- The earliest made live pointer of the kind, or nil. A key binding that starts a session that the mouse drives
  -- attaches the mouse's.
  read pointerOf: (Service, InteractorKind) -> Pointer?,
  -- Where that pointer aimed at its last update, or nil before it has one. A key binding that opens something at the
  -- mouse cursor reads the mouse's.
  read aimOf: (Service, InteractorKind) -> Aim?,
  read onPress: (Service, Owner, PressObserver) -> plugin.Effect,
  read onEdge: (Service, Owner, EdgeObserver) -> plugin.Effect,
  -- Withholds pointer delivery to surfaces that the predicate matches. Picking and gesture observers still run.
  read suppressPointing: (Service, Owner, (Surface) -> boolean) -> plugin.Effect,
  read pointingSuppressed: (Service, Surface) -> boolean,
  read onMotion: (Service, Owner, MotionObserver) -> plugin.Effect,
  -- Answers the target that moves and sizes a surface, the same table for the same surface, or nil for a surface
  -- that cannot be posed.
  read targetFor: (Service, Surface) -> Target?,
  -- Creates a rigid target over two or more distinct, visible, unlocked single targets with poses. An explicit workspace pivot permits one member.
  read groupTarget: (Service, { read [number]: Target }, vector?) -> Target?,
  -- A group and its members share a live session. A group also sees any overlapping session that blocks it.
  read sessionOf: (Service, Target) -> Session?,
  -- Answers nil when the target is dead, hidden, transform-locked, or already in a live session that does not
  -- coalesce, when the interactor cannot be attached, or when the request needs key routing that another session holds.
  -- A group reserves every member. A target is identified by its surface where it has one. The
  -- session cancels with the owner reason when its owner ends.
  read begin: (Service, Owner, SessionRequest) -> SessionControl?,
  -- Tells the user that a gesture or a chord did nothing, with the reason that the target's state gives: the transform
  -- lock, another manipulation, or no target. The notifications are limited, so repeated refusals show one.
  read refused: (Service, Owner, Refusal) -> (),
  -- Registered stages run in composition order of their owners' entries, then in registration order.
  read addStage: (Service, Owner, Stage) -> plugin.Effect,
  -- Observers run under a protected call, which reports what they raise, and hear every session's phases.
  read onPhase: (Service, Owner, PhaseObserver) -> plugin.Effect,
}

export type Capability = plugin.Capability<Service>

local capability = plugin.capability<<Service>> { name = 'lunette/interaction', version = 25 }

interaction.capability = capability

return interaction
