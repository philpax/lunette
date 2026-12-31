-- Shared recursive types and constants avoid dependencies between provider contracts.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'

local vocabulary = {}

-- An observable value. Services publish state as stores so that consumers, such as UI components, need not poll.
-- `subscribe` returns a function that ends the subscription.
export type Store<T> = {
  read get: (Store<T>) -> T,
  read subscribe: (Store<T>, (T) -> ()) -> () -> (),
}

-- `window.contentType` uses the values reported by `wp_content_type_v1`.
export type ContentType = 'none' | 'photo' | 'video' | 'game'

-- Persisted window poses use this property and the `encodePose` string format.
vocabulary.POSE_PROPERTY = 'lunette.pose'

-- A window's workspace id, `*` for a pinned window, or the empty string for a window in no workspace.
vocabulary.WORKSPACE_PROPERTY = 'lunette.workspace'

-- Higher-precedence rule sources merge later and win. Configurations can place sources relative to these values.
export type Precedences = {
  read rules: number,
  read persisted: number,
  read native: number,
}

local precedences: Precedences = table.freeze { rules = 100, persisted = 200, native = 300 }
vocabulary.PRECEDENCE = precedences

-- Pose strings contain all sixteen matrix elements because the property store rejects tables and saved poses preserve scale. Nine significant digits preserve 32-bit float values exactly.
vocabulary.POSE_ELEMENTS = 16

function vocabulary.encodePose(matrix: Mat4): string
  local elements: { number } = { matrix:unpack(true) }
  local encoded: { string } = {}
  for index = 1, vocabulary.POSE_ELEMENTS do
    encoded[index] = string.format('%.9g', elements[index])
  end
  return table.concat(encoded, ' ')
end

-- The decoder returns nil unless the stored string contains exactly sixteen finite numbers.
function vocabulary.decodePose(text: boolean | number | string | nil): Mat4?
  if type(text) ~= 'string' then
    return nil
  end
  local encoded: string = text

  local elements: { number } = {}
  local count = 0
  for word in encoded:gmatch '%S+' do
    count += 1
    if count > vocabulary.POSE_ELEMENTS then
      return nil
    end
    local number = tonumber(word)
    -- Non-finite values would place a panel unpredictably and persist across reloads.
    if not number or number ~= number or number == math.huge or number == -math.huge then
      return nil
    end
    elements[count] = number
  end

  if count ~= vocabulary.POSE_ELEMENTS then
    return nil
  end
  return lovr.math.newMat4():set(table.unpack(elements))
end

export type Tuning = {
  read reach: number,
  read grabDeadZone: number,
  read scrollScale: number,
  -- What `scrollScale` is over a toolkit panel, whose content is lunette's own.
  read toolkitScrollScale: number,
  read scrollDeadZone: number,
  read reachScale: number,
  read reachMinimum: number,
  read reachMaximum: number,
  read resizeMinimum: number,
}

vocabulary.POINTER_BUTTONS = table.freeze { 'left', 'right', 'middle', 'back', 'forward' } :: { lunette.PointerButton }

-- A button absent from `buttons` is up. The pose, origin, and direction are in runtime space, where devices are
-- tracked, and a mechanism converts them to the workspace frame that targets are posed in.
export type Input = {
  -- The interactor's effective pose, after any gain pipeline that the input's producer applies, which the ray follows.
  -- A grab of a target beyond reach follows it.
  read pose: Mat4?,
  -- The pose that a grab of a target within reach follows: the interactor's pose at full gain, with the precision
  -- modifier applied. Nil means `pose`.
  read directPose: Mat4?,
  read origin: vector,
  read direction: vector,
  -- Metres from the origin to the point of a cursor that keeps a depth over empty space, as the mouse's does. Nil for a
  -- ray without one, such as a controller's.
  read depth: number?,
  -- Analog trigger pressure ranges from 0 to 1; nil means the reader has no analog sample.
  read trigger: number?,
  read buttons: { read [lunette.PointerButton]: boolean },
  read grip: boolean,
  read scrollX: number?,
  read scrollY: number?,
  read dt: number?,
  -- Whether the user moved the interactor since the last update, for one that tells its own motion from a change of the
  -- scene or of the head, as the mouse does.
  read moved: boolean?,
}

-- The button defaults to `left` when omitted.
export type ButtonState = {
  read button: lunette.PointerButton?,
  read pressed: boolean,
  read sink: lunette.Sink?,
  read surface: Surface?,
}

-- Strength ranges from 0 to 1. Duration is measured in seconds.
export type Haptic = {
  read strength: number,
  read duration: number,
}

export type CancelReason =
  'tracking-loss'
  | 'pointer-destroyed'
  | 'surface-dead'
  | 'surface-withdrawn'
  | 'provider-replaced'
  | 'hidden'
  | 'control-removed'
  | 'disabled'
  | 'session'

-- Coordinates are surface-local and may be outside its bounds during capture.
type PointerEventFields = {
  read pointer: Pointer,
  read x: number?,
  read y: number?,
  read captured: boolean,
  read inside: boolean,
}

export type PointerEvent =
  PointerEventFields
  & (
    { read kind: 'enter' }
    | { read kind: 'leave' }
    | { read kind: 'move', read button: lunette.PointerButton? }
    | { read kind: 'press', read button: lunette.PointerButton }
    | { read kind: 'release', read button: lunette.PointerButton }
    | { read kind: 'scroll', read dx: number, read dy: number }
    | { read kind: 'cancel', read button: lunette.PointerButton, read reason: CancelReason }
  )

-- The input method behind a pointer. A session attaches interactors of one kind only.
export type InteractorKind = 'controller' | 'hand' | 'mouse'

-- A component of a target's state that a session can change.
export type Component = 'pose' | 'scale' | 'contentSize' | 'curvature'

export type ContentSize = {
  read width: number,
  read height: number,
}

-- The least and greatest content size that a resize can request. `whole` marks content counted in whole units, such as
-- a window's logical pixels, so a request is rounded to them.
export type ContentLimits = {
  read minWidth: number,
  read minHeight: number,
  read maxWidth: number,
  read maxHeight: number,
  read whole: boolean,
}

-- Whether a value is a size that a surface can take: a width or a height in metres or in content units, which is a
-- positive finite number.
function vocabulary.positiveSize(value: unknown): boolean
  return type(value) == 'number' and value > 0 and value < math.huge
end

-- A surface's cylindrical curve and the axis in radians that it bends about, as its `curve` and `curveAxis` hold them.
export type Curvature = {
  read curve: number,
  read axis: number,
}

-- A target's state, or a proposal for it, in which an absent component stays as it is. The pose is the target's pose
-- in the workspace frame, as its owner places it, and the scale is its width in metres, so a uniform scale keeps the
-- aspect ratio. The content size is its surface's content size: a scale keeps it, and a resize changes it and keeps
-- the size of one content unit, so the width in metres follows. A target applies a content size before a scale, so a
-- state with both sets the size of one content unit from the content size it holds. The curvature is the curve and
-- its axis together, so a bend and an axis edit are one component.
export type TargetState = {
  read pose: Mat4?,
  read scale: number?,
  read contentSize: ContentSize?,
  read curvature: Curvature?,
}

-- Anything a session moves or shapes. A session acts on a target only through these fields.
export type Target = {
  read dead: boolean,
  -- Hidden, such as by a workspace switch or the hide panels action, rather than closed. A hidden target's live
  -- session cancels with the hidden reason.
  read hidden: boolean,
  read transformLocked: boolean,
  -- The surface that a single target moves. A group publishes a drop for each remaining member.
  read surface: Surface?,
  -- The remaining members of a group, or nil for a single target.
  read members: { read [number]: Target }?,
  read supports: { read [Component]: boolean },
  -- Whether a content size that the target requested still awaits the client's answer. The state reports the
  -- committed content size meanwhile.
  read resizing: boolean,
  read state: (Target) -> TargetState,
  -- Answers the proposal within the target's own limits, which run after every constraint stage.
  read limit: (Target, TargetState) -> TargetState,
  -- An anchor names the edges that a scale or a content size leaves in place. A pose given with a content size takes
  -- effect with it, once the target takes the size.
  read apply: (Target, TargetState, Anchor?) -> (),
  -- Runs once a session that changed the target commits, with the committed values of the components it changed, for
  -- a target whose owner keeps a change only on commit, such as a curve that a properties store saves. Absent where
  -- the applied state is all there is to keep.
  read committed: ((Target, TargetState) -> ())?,
}

-- The reason a session is cancelled. A cancellation restores the components the session changed.
export type SessionCancelReason = 'user' | 'frame' | 'target' | 'hidden' | 'source' | 'owner'

-- What a constraint leaves free, in the workspace frame. `translation` lists directions whose span the position can
-- move in: none fixes it, one gives an axis, and two give a plane. `rotation` lists at most one axis, about which the
-- orientation can turn, and none fixes it. A missing field leaves its part free, and a false component is fixed.
export type Freedom = {
  read translation: { read [number]: vector }?,
  read rotation: { read [number]: vector }?,
  read scale: boolean?,
  read contentSize: boolean?,
  read curvature: boolean?,
}

-- What a session's own constraints leave free together, in the workspace frame, which an assist acts within.
-- `translation` is an orthonormal basis of the directions the position can move along, and `rotation` an orthonormal
-- basis of the axes the orientation can turn about: three for a free part, one for a single axis, and none for a fixed
-- part. A translation of two spans a plane; a rotation never has two.
export type Subspace = {
  read translation: { read [number]: vector },
  read rotation: { read [number]: vector },
  read scale: boolean,
  read contentSize: boolean,
  read curvature: boolean,
}

-- A constraint that a mechanism attaches to its own session, such as an axis or a plane. `free` declares what the
-- constraint leaves free, which the session's subspace takes in; a constraint without it leaves the subspace whole.
export type Constraint = {
  read run: (Session, TargetState) -> TargetState,
  read free: Freedom?,
}

-- The edges of a target that a resize or a scale moves, while the opposite ones stay in place. A dimension without one
-- grows and shrinks about its middle.
export type ResizeEdges = {
  read horizontal: ('left' | 'right')?,
  read vertical: ('top' | 'bottom')?,
}

-- A panel's place and shape that every later size is placed from, so that the edges opposite the moving ones stay where
-- this shape has them, whatever sizes the panel takes on the way. The width and height are in metres.
export type Anchor = {
  read pose: Mat4,
  read width: number,
  read height: number,
  read curve: number,
  read axis: number,
  read edges: ResizeEdges,
}

-- A read-only view of one live manipulation of one target, which any plugin can observe. Only the owner that began the
-- session changes it, through the control that `begin` answers. `live` turns false at its commit or cancellation.
export type Session = {
  read target: Target,
  read live: boolean,
  -- The kind of the interactors the session accepts, set by its first interactor.
  read kind: InteractorKind?,
  -- A copy of the target's state when the session started, which a cancellation restores.
  read start: TargetState,
  read interactors: { read [number]: Pointer },
  -- Whether the session holds key routing, and so receives every key press and text event before the bindings broker.
  read keyRouting: boolean,
  -- What the session's own constraints leave free together. It changes when the owner sets new constraints.
  read subspace: Subspace,
  -- The edges that a resize or a scale drag moves, as its request names them, so an assist snaps those edges. Nil for a
  -- session that drags no edge.
  read edges: ResizeEdges?,
  -- The modifier that chose the session over another that the same gesture starts without it. It has its usual meaning
  -- during a manipulation, such as slowing the cursor, only once the user has let go of it.
  read chosenBy: lunette.ModifierName?,
}

-- Press bookkeeping remains private to the interaction provider.
export type Pointer = {
  read kind: InteractorKind,
  read seat: lunette.Seat?,
  read tuning: Tuning,
  read hovered: Surface?,
  read hitX: number?,
  read hitY: number?,
  read distance: number?,
  -- The live session the pointer drives. While it has one, its updates go to the session's mechanism instead of
  -- picking and delivery.
  read session: Session?,
  read dead: boolean,
  read update: (Pointer, Input, { read [number]: Surface }) -> (),
  read withdraw: (Pointer) -> (),
  -- Cancels only this surface's active gestures. Held buttons require an observed release before another press.
  read cancel: (Pointer, Surface, CancelReason) -> (),
  -- Moves this pointer's captures from one surface to another without a release or a cancel, so a press on a menu's
  -- opener can drag onto the menu and release there. Answers whether any capture moved.
  read transfer: (Pointer, Surface, Surface) -> boolean,
  read destroy: (Pointer) -> boolean,
  read hover: (Pointer, Surface?) -> (),
  read setButton: (Pointer, ButtonState) -> (),
  -- Gives the sink keyboard focus as a press does, or ends the focus that the pointer gave.
  read focus: (Pointer, lunette.Sink?) -> (),
  -- Gives the sink keyboard focus because the pointer moved onto it, and answers whether the sink has focus then.
  read followFocus: (Pointer, lunette.Sink) -> boolean,
  -- Returns false when the pointer has no device to pulse.
  read vibrate: (Pointer, Haptic) -> boolean,
}

export type FrameColor = { read [number]: number }
export type FrameStyle = {
  read headerHeight: number,
  -- The space that the owner leaves between the panel and its header while the border does not join them, or none.
  read headerGap: number?,
  read headerRadius: number,
  read borderThickness: number,
  read borderDepth: number,
  read borderColor: FrameColor,
}
export type FrameAttachment = {
  read update: (FrameAttachment, FrameStyle) -> (),
  read isJoined: (FrameAttachment) -> boolean,
  read dispose: (FrameAttachment) -> (),
}

type SurfaceFields = {
  read attachFrame: ((Surface, plugin.Owner, FrameStyle) -> FrameAttachment)?,
  read dead: boolean,
  read grabbable: boolean?,
  -- A top-level movable toolkit panel eligible for selection. Native panels are identified by their kind.
  read selectable: boolean?,
  -- Answers whether a primary-button edge at the current hit begins a spatial grab instead of a click.
  read triggerGrabs: ((Surface, number, number) -> boolean)?,
  -- Answers whether a trigger press at the point begins a drag on a control, such as a slider, instead of a click.
  -- A laser leaves its ray live for such a press, because holding it still would fight the drag.
  read triggerDrags: ((Surface, number, number) -> boolean)?,
  -- A composite surface can direct its grab to an owning surface offered alongside it.
  read grabTarget: ((Surface) -> Surface?)?,
  -- Answers whether a point of the surface belongs to its panel's frame, such as a titlebar, a header band, or a
  -- handle, rather than to content. Absent where the whole surface is content.
  read frameAt: ((Surface, number, number) -> boolean)?,
  -- Which part of a panel's frame a point of the surface is, where the surface is a frame around a panel: an edge or a
  -- corner that resizes, or a handle with an operation of its own. Absent on a titlebar and a header band.
  read framePartAt: ((Surface, number, number) -> 'frame-edge' | 'handle')?,
  -- Gives the surface's own content keyboard focus because the mouse moved onto it, and answers whether the content has
  -- focus then. Absent where the content takes no keys, or takes them through its sink.
  read followFocus: ((Surface) -> boolean)?,
  -- Picking prefers a hit on a surface with a higher priority over a nearer hit, and treats nil as 0. Recovery
  -- surfaces use it so that a broken surface in front of them cannot cover them.
  read pickPriority: number?,
  -- The surface that this one takes input over even where that surface or its frame is nearer, as a popup does over the
  -- panel that it belongs to.
  read above: Surface?,
  -- Asks for the surface to close, as its close control does, and answers whether it has one. A window's client decides
  -- what follows. Absent on a surface that never closes this way.
  read requestClose: ((Surface) -> boolean)?,
  -- A name that identifies the surface across reloads and sessions, so placement memory can return it to where the
  -- user left it. Surfaces without one are placed by their owners alone.
  read placementKey: string?,
  -- Whether the panel is hidden, such as by a workspace switch or the hide panels action, rather than closed. A hidden
  -- panel takes no input until its owner shows it again. A toolkit surface is also dead while it is hidden.
  read hidden: boolean?,
  -- Input lock: the content takes no input. It is independent of `transformLocked`.
  read locked: boolean?,
  -- Transform lock: the pointer grab path refuses to move or resize the surface. Its owner still poses and sizes it.
  read transformLocked: boolean?,
  -- Relative to the workspace frame; `raycast` takes runtime-space rays.
  read pose: Mat4?,
  read width: number?,
  read height: number?,
  -- The surface's cylindrical curve and the axis it bends about, for an attached panel placed on its edge.
  read curve: number?,
  read curveAxis: number?,
  read sink: ((Surface) -> lunette.Sink?)?,
  read raycast: (Surface, vector, vector, boolean?) -> (number?, number?, number?),
  read project: ((Surface, vector, vector) -> (number?, number?, number?))?,
  read onPointer: ((Surface, PointerEvent) -> ())?,
  read setPose: ((Surface, Mat4) -> ())?,
  -- Sets the width in metres, or the height, and keeps the content size.
  read setSize: ((Surface, number?, number?) -> ())?,
  -- Sets the curve and its axis. A commit keeps the change as the owner keeps its committed properties, and a preview
  -- only shows it. Absent where the surface does not bend.
  read setCurvature: ((Surface, Curvature, boolean) -> ())?,
  read setHighlighted: ((Surface, boolean) -> ())?,
  -- The content size: logical pixels for a window or a monitor mirror, and layout units for a toolkit panel. The width
  -- in metres over the content width is the size of one content unit, which a resize keeps and a scale changes. A
  -- change of a client's buffer scale changes neither.
  read contentWidth: number?,
  read contentHeight: number?,
  -- The content sizes a resize can request, such as a client's size hints.
  read contentLimits: ((Surface) -> ContentLimits)?,
  -- Requests a content size and keeps the size of one content unit, so the size in metres follows the content. A
  -- window panel follows the size its client commits, which can differ from the request. A width in metres sets the
  -- size of one content unit from the requested width instead. An anchor places the surface at each size that it takes
  -- from then on, until something else poses, sizes, or bends it, or a moment after the client has answered. Absent where
  -- the content size is fixed, such as a monitor mirror's.
  read setContentSize: ((Surface, number, number, number?, Anchor?) -> ())?,
  -- Whether a requested content size still awaits the client's answer, which is the commit that acknowledges the
  -- request, whatever size it carries.
  read resizing: boolean?,
  -- Stops waiting for a requested content size, so `resizing` answers false until the next request. The interaction
  -- service calls it once its resize deadline passes, so a client that never answers stops holding the surface's
  -- resizes. Absent where a resize never waits.
  read abandonResize: ((Surface) -> ())?,
}

-- Luau rejects the recursive `SurfaceFields` alias and makes `setPose` ambiguous in an intersection.
type MovableFields = {
  read attachFrame: ((Surface, plugin.Owner, FrameStyle) -> FrameAttachment)?,
  read dead: boolean,
  read grabbable: boolean?,
  read triggerGrabs: ((Surface, number, number) -> boolean)?,
  read grabTarget: ((Surface) -> Surface?)?,
  read frameAt: ((Surface, number, number) -> boolean)?,
  read framePartAt: ((Surface, number, number) -> 'frame-edge' | 'handle')?,
  read followFocus: ((Surface) -> boolean)?,
  read pickPriority: number?,
  read placementKey: string?,
  read hidden: boolean?,
  read locked: boolean?,
  read transformLocked: boolean?,
  read pose: Mat4?,
  read width: number?,
  read height: number?,
  -- The surface's cylindrical curve and the axis it bends about, for an attached panel placed on its edge.
  read curve: number?,
  read curveAxis: number?,
  read sink: ((Surface) -> lunette.Sink?)?,
  read raycast: (Surface, vector, vector, boolean?) -> (number?, number?, number?),
  read project: ((Surface, vector, vector) -> (number?, number?, number?))?,
  read onPointer: ((Surface, PointerEvent) -> ())?,
  read setPose: (Surface, Mat4) -> (),
  read setSize: ((Surface, number?, number?) -> ())?,
  read setCurvature: ((Surface, Curvature, boolean) -> ())?,
  read setHighlighted: ((Surface, boolean) -> ())?,
  read contentWidth: number?,
  read contentHeight: number?,
  read contentLimits: ((Surface) -> ContentLimits)?,
  read setContentSize: ((Surface, number, number, number?, Anchor?) -> ())?,
  read resizing: boolean?,
  read abandonResize: ((Surface) -> ())?,
}

export type Surface =
  SurfaceFields
  & (
    { read kind: 'window', read source: lunette.Window }
    | { read kind: 'monitor', read source: lunette.Monitor }
    | { read kind: nil }
  )

export type Movable =
  MovableFields
  & (
    { read kind: 'window', read source: lunette.Window }
    | { read kind: 'monitor', read source: lunette.Monitor }
    | { read kind: nil }
  )

return vocabulary
