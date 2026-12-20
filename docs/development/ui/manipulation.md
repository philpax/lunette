# Manipulation

Manipulation changes where a target is and what shape it has: its position, orientation, distance, scale, content size, and curvature. Use delivers input to a target's contents: hover, press, scroll, drag, and text. Both have a coarse form, for large changes made quickly, and a fine form, for small changes made accurately. Motion controllers, mouse and keyboard, and tracked hands each reach every form of both, through mappings that differ by input method.

The [manipulation contract guarantees](../../../lua/lunette-contracts/docs/manipulation.md) own the session, selection, and workspace frame guarantees that plugins rely on, and the [history guarantees](../../../lua/lunette-contracts/docs/history.md) own undo and redo. The [bindings reference](../../users/bindings/README.md) owns every default binding. Design text names an operation by its role, such as the precision modifier, and does not restate its keys or buttons. [Desktop configuration](../../users/desktop-configuration.md#moving-and-shaping-panels) owns the user workflow. [Host desktop](../native/host-desktop.md#input-capture) owns host input capture and its release guarantees.

## Terms

- A target is anything a session can move or shape: a window panel, a monitor mirror, a toolkit panel, or a toolkit node that claims `manipulate`. A target reports its current state and its limits, and applies the state a session proposes. Its state is its pose, scale, content size, and curvature.
- A session is one live manipulation of one target, from its start to its commit or cancellation. The interaction service owns sessions.
- A mechanism is a plugin that starts sessions and turns input into proposed states. Direct grab, the keyboard chords, the gizmo, the inspector, and the frame handles are mechanisms.
- A policy is the rule by which a mechanism maps an interactor's motion to a proposed state, such as how a grabbed panel turns as it moves.
- A constraint stage adjusts a proposed state before the session applies it, such as an axis restriction, an alignment snap, or a target's size limit. A stage registered with the interaction service is either a constraint, which applies to every live proposal, or an assist, which applies only within the session's own constraints and skips exact proposals; [Sessions](#sessions) defines both.
- The workspace frame is the reference frame that defines up, forward, and the origin of the workspace. Panel poses are stored relative to it.
- The selection is the set of targets that the precise tools act on.
- The history is the desktop-wide list of undoable changes that the history service holds. An entry is one change in it.
- Scale changes a target's physical size in metres. Resize changes a target's content size in pixels or layout units. No other term names either operation.

## Requirements

Every operation has a coarse and a fine form through motion controllers alone, as the [VR requirement](requirements.md) demands. Mouse and keyboard reach the same operations through different mappings, and the [bindings reference](../../users/bindings/README.md) records both. A two-handed gesture is never the only path to an operation.

Tracked hands are a supported input method in the design. Every mechanism acts on interactors and sessions rather than on controller buttons, and every binding has a hand gesture where one is defined. Hand tracking does not work in overlay mode, so hand mappings are verified only under fake XR. No mechanism depends on an input that a hand cannot produce.

Controllers and mouse and keyboard operate at the same time. A user can move panels with a controller while typing and pointing with the mouse, and neither input method disables the other.

## Scale and resize

Scale changes a target's size in metres and keeps its content size, so text and controls grow with it. Resize changes the content size and keeps the pixel density, so a window panel grows in metres as it gains pixels: a terminal gains rows and columns at the same text size.

A window's content size is its logical surface size, not its buffer size, and its pixel density is measured per logical pixel. The [output scale plugin](../../../lua/lunette-plugins/scale/output-controller/README.md) changes a client's buffer scale with the panel's distance, which changes the number of buffer pixels and leaves the logical size unchanged, so it does not change a panel's size in metres.

A window client resizes at its own pace and can commit a size other than the one requested. A resize follows the committed size, never the requested one, and the panel's metre size follows the committed size at the kept density. A toolkit panel resizes by reflowing its layout into the new layout size at its current scale. A monitor mirror has a fixed content size, so it scales and does not resize.

Uniform scale is the only scale operation. A target's aspect ratio changes only through resize.

## Workspace frame

The workspace frame has an origin and an orientation. By default it is gravity-aligned: its up is the runtime's up, and recentering takes the head's yaw and position while keeping the floor height. With the lying-down setting enabled, recentering takes the head's full orientation, so forward points along the head's view and up points towards the crown of the head. The lying-down frame's origin lies an eye height below the head along the head's up, so content placed for a floor origin with the eyes at that height, such as the arc layout, rule poses, and saved arrangements, lands around the head as it does for a standing user. The eye height is the head's height above the floor at the most recent gravity-aligned recenter, kept with the frame, or 1.5 m before there has been one. This follows the reset behaviour of Meta's Lying Down Mode, and it lets a reclining user place the whole workspace overhead with one action. The setting takes effect at the next recenter, and its toggle sits beside the recenter action in the wrist menu. The default frame is the runtime reference space's origin, with gravity up and -Z forward.

Recenter is one action. It always resets the workspace frame within lunette, on every runtime. Where the runtime supports recentering and the runtime recenter setting is on, which it is by default, the same action also moves the runtime's shared origin, gravity-aligned, and the frame is then computed relative to the new origin. Applications beneath the overlay, such as games, share that origin, so they follow the same recenter. WayVR keeps a runtime recenter separate from the recenter of its own overlays and compensates its overlay poses when the runtime origin moves. lunette combines the two so that one action keeps a game and the workspace consistent with each other, and a user does not recenter twice or choose between them. A recenter made outside lunette, such as the runtime's own system recenter, moves the runtime origin and lunette's panels with it, because the frame is relative to the runtime origin; lunette applies no compensation, so the workspace and the applications beneath it stay consistent in that case too. Such a recenter cancels live sessions with the frame reason and reverts them, as a recenter within lunette does. A tilted shared runtime space for games, such as WayVR's horizon mode, is out of scope: the runtime origin stays gravity-aligned, and only the workspace frame takes the lying-down orientation. [LÖVR integration](../native/lovr-integration.md#runtime-playspace-reset) owns the runtime mechanism.

lunette does not detect a reclining user. A user lying on their back without the lying-down setting keeps a gravity-aligned frame, so panels that the user places on the ceiling lie near the frame's up axis as seen from the head. Within the small cone around that axis, a grabbed panel's roll keeps its last value, as [Direct grab](#direct-grab) describes, and outside the cone roll follows the frame's up, which is gravity's up. Ceiling panels therefore do not stay upright relative to the user. The user documentation points a user lying down to the lying-down setting followed by a recenter, which makes the frame's up point towards the crown of the head.

Panel poses are stored relative to the workspace frame. Every panel pose that a plugin supplies or reads is frame-relative, and the panels service converts it to runtime space for drawing and picking. Recentering therefore carries the workspace with the frame, and the panels keep their arrangement relative to the user. The frame itself persists across runs in its own versioned store, so a restart restores both the frame and the poses relative to it. Every store that saves poses, including the arrangement and placement memory, saves frame-relative poses in a versioned format, and a reader migrates poses saved in runtime space by treating the default frame as their reference. The UI host saves no poses and reads its earlier runtime-space poses the same way. [Panel persistence](../../../lua/lunette-plugins/layout/persistence/README.md) and the other stores' READMEs own the formats.

Facing, layouts, alignment snapping, the gizmo's frame axes, and the inspector's coordinates all use the workspace frame. None of them reads gravity or the head's orientation directly. A change to the frame, or a change of the runtime origin made outside lunette, cancels every live session with the frame reason and reverts its target, because a proposed state computed in the old frame or against the old origin has no meaning after the change. Replacing the frame provider is a frame change only when the frame's value changes. While no frame provider runs, the panels service uses the last persisted frame, so a provider outage leaves every panel in place.

The [workspace frame provider](../../../lua/lunette-plugins/session/workspace-frame/README.md) owns the frame, the recenter action, the runtime recenter setting, and the lying-down setting.

## Sessions

The interaction service owns sessions. A mechanism starts a session on a target, proposes states while it runs, and ends it with a commit or a cancellation. A target has at most one live session. A second request for the same target is refused, except that the mechanism owning the session can attach further interactors to it, as a two-handed grab does. It attaches only interactors of the same kind as the first, so a mouse cannot join a controller's grab.

Each proposed state passes through the constraint stages in a fixed order:

1. The constraints the mechanism attached to the session, such as an axis or a plane.
2. The stages registered with the interaction service for every session, such as alignment snapping, in registration order. Registration follows desktop composition order, so the order is deterministic and a patch controls it.
3. The target's own limits, such as a minimum size, a client's size hints, or a fixed content size.

A registered stage declares itself a constraint or an assist. A constraint, such as a stage that keeps panels upright, applies to every live proposal. An assist, such as alignment snapping, applies only within the subspace that the session's own constraints leave free, so it never pulls a gizmo drag off its axis. An assist also skips exact proposals, because the user stated the value: typed values, inspector entries, and nudges. Undo, redo, the revert of a cancellation, and the face action skip both kinds and pass only through the target's limits, because each applies an exact state.

The session applies the constrained state to the target at once, so the user sees the result while the session is live. A commit keeps the applied state, and the interaction service records an entry for it in the [history](#undo). A cancellation restores the components of the target's state that the session changed to their values at the session's start, and leaves the other components as other writers left them. A cancellation carries a reason from a closed set that the contract owns: the user cancelled, the frame or the runtime origin changed, the target was closed or destroyed, the target was hidden, the input source driving the session ended, or the mechanism that started the session stopped. Replacing the interaction provider stops every mechanism that requires it first, so its sessions end with the mechanism reason. The transform lock refuses every session on its target, including curvature and resize. A transform lock that engages during a session commits it at its current state, because the lock preserves the panel where the user stopped it.

An interactor that loses tracking for longer than a short grace period commits its session at the current state, so the target stays where the user last placed it; only explicit cancellations revert. Host input capture that releases during a session that the mouse or the keyboard drives cancels the session with the source reason, because those devices then belong to the host desktop again. Hiding a target, through a workspace switch or the hide panels action, cancels its live session with the hidden reason and removes it from the selection.

A session that requests key routing receives every key press and text event before the bindings broker and the focused route while it is live. Every session that the mouse starts requests key routing, so the modifiers held during a mouse gesture, such as the precision and increment modifiers, reach the session and never the focused window. The session consumes the presses and text it receives, including those it does not handle, and the releases of those presses, so a stray key typed during a keyboard transform never reaches the focused window. A release whose press went to another sink still goes to that sink, as [native input](../native/input.md#drag-and-drop) states, so a key held when the session starts is released where it was pressed. When the session ends, a key that it consumed and that is still held produces no press elsewhere. Keyboard-driven sessions use this so that axis keys, typed values, commit, and cancel reach the session. At most one session holds key routing at a time, and a session that requests key routing while another holds it is refused at its start, unless the other session coalesces, which then commits first. Key routing ends with the session. The native capture toggle is outside key routing and always reaches the native layer.

A session publishes a hover phase while it moves a target and a drop phase when it commits. A layout uses these phases to offer slots and to decide membership; manipulation mechanisms do not decide layout membership. [#71](https://github.com/philpax/lunette/issues/71) owns that policy.

### Targets

A target exposes its pose in the workspace frame, its scale, its content size and content limits where it has content, its curvature where it can bend, and the operations it supports. A target that is closed or destroyed while a session is live cancels the session with the target reason. Its closure also drops its entries from the history, as [Order and coalescing](#order-and-coalescing) describes. Content resize on a window target issues a client resize request and reports the size the client commits.

A toolkit node target belongs to a kind that claims `manipulate` and owns its own pose, such as a gizmo or a volumetric preview. The kind applies the proposed state itself. The host provides no general per-node transform.

The session acts on a target through this interface alone. A group of targets, such as a multi-window selection in [#98](https://github.com/philpax/lunette/issues/98), implements the same interface as a single rigid frame over its members. Sessions, constraints, the gizmo, and the inspector then act on the group without change.

## Undo

Undo is a separate history service, `lunette/history`, which the [history provider](../../../lua/lunette-plugins/session/history/README.md) provides. The interaction service is one producer of entries and does not own the history. Layout membership in [#71](https://github.com/philpax/lunette/issues/71), workspace membership in [#80](https://github.com/philpax/lunette/issues/80), and tag edits record entries in the same history by declaring their own kinds. A history inside the interaction service would make those plugins depend on manipulation sessions for changes that are not sessions, and a separate history per producer would make one undo binding revert different things depending on which producer answers. The [history guarantees](../../../lua/lunette-contracts/docs/history.md) own the behaviour that producers rely on.

Undo is reachable through a binding, a menu action, and the inspector. It covers committed coarse manipulation as well as precise manipulation, because an accidental grab commits on release and a cancellation is no longer possible after that. The history provider owns the undo and redo bindings and contributes Undo and Redo, each labelled with the change it would apply, to the wrist menu and the panel context menu.

### Entries and kinds

An entry is plain serialisable data: a kind name and kind version, a label, a subject identified by a stable identity, the before and after values of only the components that the change made, and an optional coalescing key. The subject's identity is a placement key or a window identity and never a handle, because a handle dies with its panel and with a source reload, and a handle cannot be saved.

A plugin declares a kind as a typed declaration with a name, a version, and a schema from the [contract schemas](../../../lua/lunette-contracts/schemas/README.md) for its values. The declaration carries the values' Luau type, so recording and applying are typechecked against the same shape. The service validates the values against the schema when an entry is recorded and again before it is applied, and it rejects values that are not plain data. The second validation catches an entry whose kind's owner has been replaced by code that reads its values differently.

The owner of a kind registers a handler that checks an entry and applies it. The check answers ready, or a reason: the subject is hidden or locked, or its values changed since the entry was recorded. Apply goes through the producer's normal path, so every rule of that path still holds. A manipulation entry applies as a session that commits at once, so it passes through the target's limits, publishes a drop phase that layouts observe, and is refused by the transform lock. An undone resize therefore issues a client resize request and follows the committed size. A resize entry is recorded once the client commits a size, or once a deadline passes, and holds the size the client committed. The manipulation handler also refuses an entry while another session on its target is live. A handler error runs under a protected call and becomes a refusal.

### Order and coalescing

The history is one linear, bounded list for the whole desktop. Undo never skips an entry: a refused entry stops undo with its reason, because reverting an older change past a refused one would reorder the user's changes. A new record discards the entries after the position, and nothing is recorded while an undo or a redo applies. Grouping makes one entry from several changes, such as a layout change that moves several panels or a group move in [#98](https://github.com/philpax/lunette/issues/98).

Consecutive nudges, or consecutive wheel notches, on one target extend one live session, which commits once a short interval, the coalescing interval, passes without another step. A burst of small steps therefore gives one session, one drop phase, one save, and one history entry. An undo, redo, or other session request on the target during the coalescing interval commits the coalescing session first, so undo reverses the burst at once rather than being refused. A request for key routing commits a coalescing session that holds it in the same way, because a burst of wheel notches holds key routing and would otherwise refuse the next mouse gesture on another panel for the rest of the interval. Separate sessions merged only in the history would publish a drop phase and save the arrangement at every step. The history's coalescing key remains available to producers whose changes are separate commits.

Layouts, rules, restores, and clients also change targets. An entry therefore records only the components its change made, and the check refuses it, with a reason, when the current value of those components differs from the value the entry expects, because applying the entry would discard the other writer's change. The check also refuses an entry while its subject is hidden. When a subject closes or is destroyed, its producer reports the closure to the history service, which drops the subject's entries, so a closed panel never blocks undo.

### Reload and persistence

When the owner of a kind ends, the kind is unavailable, and its entries are refused with a reason until a handler registers again. The history survives a plugin restart, in which the plugin manager stops a provider and starts it again, because the history provider keeps its entries in factory state across activations, as panel persistence does for the loaded arrangement. Undo therefore reaches changes made before a producer restarted once the producer has registered its handler again. A source reload clears the history, because it clears module state and no mechanism carries Lua data across it. The history does not persist across runs. Entries are versioned, schema-validated plain data, so a persistent store can be added without a change to any kind.

## Mechanisms

Each mechanism is an independent plugin in the `manipulation` category. A user disables or replaces one through a desktop patch without replacing the interaction service or the other mechanisms. The [manipulation category guide](../../../lua/lunette-plugins/manipulation/README.md) lists the plugins and their responsibilities.

Mechanisms communicate only through the interaction, selection, and workspace frame contracts. A mechanism does not import another mechanism's entry or implementation. Reusable geometry has no activation and lives in category libraries with explicit public exports: facing and constraint geometry, gain stages, alignment geometry, gizmo geometry, and cursor projection. Importing a library acquires no resources and caches no service. This keeps the libraries movable into the shared library root of [#76](https://github.com/philpax/lunette/issues/76) without change.

The interaction service has no owner `constrain` hook. A plugin that restricts poses registers a constraint stage with the interaction service and declares it a constraint or an assist, and the stage applies from its registration until its owner ends.

The panel context menu takes contributions through the menu contract, so a mechanism adds its actions without importing the titlebar's owner. Direct grab contributes the face action, the selection service contributes the adjust action, and the history provider contributes Undo and Redo, each labelled with the change it would apply. The wrist menu lists Undo and Redo among its actions.

## Direct grab

Direct grab moves a target with a pointing interactor: a controller, a hand, or the mouse cursor. A grab starts with the grab control on a grabbable surface, or with the primary control on a surface that answers `triggerGrabs`, such as a titlebar.

The target's position follows the interactor. Its orientation turns to face the position of the user's head, and it keeps the orientation offset it had relative to that facing direction when the grab started. A panel that faced the user keeps facing the user wherever it moves, and a panel the user tilted back keeps that tilt. Roll follows the workspace frame's up. The policy reads the head's position, not its orientation, so turning or tilting the head does not turn a held panel, and the policy behaves the same for a seated, standing, or reclining user. Facing has no defined roll when the target lies within a small cone around the workspace frame's up or down axis as seen from the head, so roll keeps its last value there. A target at the head's position has no direction to face, so it keeps its orientation.

Holding the rigid-follow modifier during a grab makes the target follow the interactor's full pose, as an object held in the hand does. This is the coarse rotation path for controllers. Releasing the modifier returns to the facing policy with the orientation offset the target has at that moment.

The depth axis moves a grabbed target nearer or farther along the interactor's ray. Its speed is proportional to the target's current distance, so a distant panel crosses the room quickly and a near panel moves in small steps. The yaw axis turns a grabbed target about the workspace frame's up, which gives a one-handed coarse rotation on a single axis. Single-axis control is easier to perform accurately than free rotation; [Research](research.md#manipulation-research) records the evidence.

A second interactor of the same kind grabbing the same target joins the session and scales the target uniformly by the change in distance between the interactors; two hands also turn it, as [Hands](#hands) describes. When either interactor releases or loses tracking, the session continues as a one-handed grab with the remaining interactor, rebased so the target does not jump. Scale is also reachable one-handed through the scale handle, the gizmo, and the inspector.

The face action, in a panel's context menu, clears the orientation offset so the panel faces the user. It runs as a session that commits at once, so the transform lock refuses it and it enters the undo history.

## Gain and filtering

Interactor motion passes through a pipeline of stages before it reaches pointing or a session. Each stage is replaceable, and the default pipeline has three:

1. Filtering removes tremor from the interactor's pose with an adaptive filter that smooths slow motion more than fast motion. The filtered pose never trails the interactor's pose by more than a small bound, so a fast re-aim reaches its new target within one frame.
2. Speed-based gain scales slow motion down and passes fast motion through at full gain. When motion is fast, the effective pose converges back to the interactor's pose, so the offset that slow motion accumulates does not persist. Only the motion beyond the fast speed returns the offset, so the catch-up hides within quick motion, and a jump removes the whole offset.
3. The precision modifier reduces gain to a fraction of full gain while it is held. The offset does not return while it is held, so a quick correction does not undo a slow placement.

The laser provider owns the pipeline for every ray it produces, including a tracked hand's pinch ray, and the pipeline covers only those rays. The mouse cursor applies its own gains, as [Cursor](#cursor) describes. The pipeline applies to ray pointing and to grabs of targets beyond arm's reach. A grab decides once, at its start, whether its target is within or beyond reach, so the gain does not change during the motion. A grab of a target within reach follows the interactor at full gain, because a held object that slides away from the hand is disorienting. The offset that the gain stages accumulate during a grab, or during any other session that the ray drives, is discarded when the session ends. The precision modifier still applies within reach. The drawn ray is the effective ray, so the ray the user sees is the ray that picks, and a press samples the ray that was last drawn.

The same pipeline serves fine use and fine manipulation: a user holds the precision modifier to press a small control on a distant panel, and holds it to place a panel accurately. A velocity-scaling technique in the manner of PRISM, which scales motion continuously by hand speed and holds the target still below a threshold, is an alternative gain stage rather than the default. The laser provider's trigger lock remains in the pipeline for presses, as [Ray robustness](input.md#ray-robustness) describes.

The pipeline's constants need headset tuning. The laser provider's options own them, and a headset trial records the tuned values with that plugin.

## Precise tools

### Selection

The selection service holds the selection. Its set holds at most one target, and [#98](https://github.com/philpax/lunette/issues/98) raises that limit without changing the service. A user selects a target through the adjust action in the panel context menu, or through the adjust binding over a panel. Selecting a panel shows the gizmo and opens the panel's Settings popup at the Transform section. The done action in the gizmo and in the Transform section, selecting another target, the adjust action or the adjust binding on the selected target, and closing the target each clear the selection. The escape key does not clear the selection, because the selected panel's content keeps keyboard focus and receives it.

Selection never takes keyboard focus. The selected panel's content keeps receiving pointer and keyboard input, so a user adjusts a window while continuing to work in it. Coarse manipulation needs no selection and works on any grabbable target.

### Gizmo

The gizmo appears on the selected target. It has three translation arrows, three plane handles, three rotation rings, and one uniform scale handle. It pivots at the target's centre, sits slightly in front of the target's surface, and keeps a constant angular size, which is the convention in CAD tools. Its axes follow the target's own axes by default, and a toggle switches them to the workspace frame's axes. On a curved panel, the gizmo sits on the chord through the panel's edges, in front of the panel's centre.

A gizmo handle takes pointer input where it overlaps the target's content, and the content remains usable elsewhere. A toggle hides the gizmo and leaves the inspector available. The hide and frame-axes toggles are controls in the Transform section, so they stay reachable in VR, and the hidden state persists as a user setting. Dragging a handle starts a session constrained to that handle's axis, plane, rotation axis, or scale, so a shaking hand moves the target along one degree of freedom only.

### Inspector

The inspector is a Transform section in the panel Settings popup, contributed through the popup's outlet. It shows and edits the state of the popup's panel, and it is available whenever the popup is open, whether or not the panel is selected:

- Position as Cartesian coordinates in metres in the workspace frame.
- Orientation as yaw, pitch, and roll in degrees, as intrinsic angles: yaw turns the panel about the workspace frame's up, pitch then tilts it about the panel's rotated horizontal axis, and roll then turns it about the panel's normal. Pitch on a yawed panel therefore tilts it rather than rolling it, and an upright panel has zero pitch and roll.
- Scale as a size in metres and a scale factor.
- Content size in logical pixels or layout units, and the pixel density per logical pixel, where the target has content.

Curvature is edited through the Settings popup's existing curvature controls, which sit beside the Transform section. The Transform section does not duplicate them.

Coordinates in the workspace frame stay meaningful when the user reclines, because the frame reclines with them. Yaw, pitch, and roll lose a degree of freedom at a pitch of 90 degrees, which a panel lying flat like a table reaches. The inspector accepts that limitation because the alternatives, such as quaternion fields, are not editable by hand. An inspector with other coordinates, such as spherical coordinates around the user or coordinates relative to a layout, is a separate plugin or section.

Editing a field previews the change, a release or a valid entry commits it, and closing the popup reverts an uncommitted change. This is the pattern the curvature controls already follow. Each committed edit is a session and enters the undo history. An entered value is an exact proposal, so snapping does not alter it.

### Snapping

Alignment snapping applies during every session, coarse sessions included. Both snapping stages are assists, so they act only within the subspace that the session's own constraints leave free and leave exact proposals unchanged. Alignment snapping snaps a target to the edges and centres of other panels, to the plane of another panel, to equal spacing between panels, and to level and facing orientations in the workspace frame. For curved panels, sharing a plane means sharing the bend axis and radius. The snapping plugin draws a guide for each active snap. Holding the snap suspension modifier disables alignment snapping until the modifier is released. A setting turns alignment snapping off entirely.

Increment snapping applies only while the increment modifier is held, and it replaces alignment snapping while it applies. It quantises translation, rotation, and scale to configured steps. Controllers have no separate suspension modifier, because every spare control on a grabbing controller already has a role and the remaining inputs belong to recovery bindings; holding the increment modifier is the controller path to placement without alignment. The snapping plugin owns the thresholds and steps.

### Handles

The frame attached around a panel carries its handles, so the content's clip does not cut their hit areas. The frame's edges and corners resize the content, following desktop convention: an edge changes one dimension, and a corner changes both. A separate scale handle scales the panel. On a curved panel, the edge handles follow the curved edges. A target that cannot resize shows no resize handles. Dragging a handle starts a session, so handles take part in snapping, cancellation, and undo like every other mechanism.

## Mouse and keyboard

### Capture

Host input capture takes the physical mouse and keyboard from the host desktop and delivers them to lunette. The capture toggle binding starts and ends capture. It is a field of `conf.luau` that the native layer reads at startup and recognises before any Lua code runs, so a running plugin cannot change it. With the portal source, only the host pointer crossing a screen-edge barrier starts capture, and the toggle only ends it. The native layer also releases capture on its own, including when the Lua frame stalls, when the XR session stops being visible, when the host locks its screen or sleeps, and when the process exits. A Lua failure therefore cannot hold the user's input. Loss of XR focus alone, such as a runtime dashboard opening over lunette, does not release capture. The native layer refuses to start capture while the XR session is not visible. While capture is active, it inhibits the host's idle handling, because the host sees no input and would otherwise lock or blank its screens, which also darkens the monitor mirrors. [Host desktop](../native/host-desktop.md#input-capture) specifies the capture sources, the devices that capture takes, every release path, and the protection against capturing lunette's own injected input.

Captured events reach Lua through the frame dispatch, the same path as events from the desktop window, and each event carries its source. The cursor, the bindings broker, and physical routing handle captured and window input without separate paths. The desktop simulator can capture input too. It has no XR session, so the release and the start refusal that depend on the XR session do not apply there.

The [host capture plugin](../../../lua/lunette-plugins/input/host-capture/README.md) presents capture in VR. It adds the capture toggle to the wrist menu, posts a notification on each transition and on each automatic release with its reason, and shows the capture state on the wrist gauntlet.

### Key routing

While capture is active, key and text events reach the focused route, as [the input protocol](../../../lua/lunette-contracts/docs/input.md) specifies. The lunette modifier marks chords and mouse gestures that belong to lunette, and configuration chooses it. Without capture, the desktop window receives keys only after the host compositor, so in the desktop simulator the host can intercept chords with the lunette modifier before lunette sees them. The bindings broker consumes only the chords that a plugin binds and forwards every other chord, including other chords that use the lunette modifier. A nested window manager in a monitor mirror therefore receives its own modifier chords.

The broker withholds a pressed modifier only while a bound chord in an active context could still match, and only until the next key shows whether the chord is bound. An ordinary modifier chord that no binding begins with reaches the focused route without delay. A bound chord is consumed whole, so a nested window manager never sees a stray modifier press or tap. An unbound chord, or a modifier pressed and released alone, is forwarded in its original order. The broker also withholds a modifier that begins a bound mouse gesture, so a lunette mouse gesture never forwards a stray modifier tap to the focused window.

The passthrough binding forwards the next chord or mouse gesture unchanged even when lunette binds it. A chord that both lunette and a nested window manager bind reaches the nested window manager through the passthrough binding. A live session that requests key routing receives every key before the broker, as [Sessions](#sessions) describes. Mirror passthrough precedes both, as [Mirror passthrough](#mirror-passthrough) describes.

### Cursor

The mouse drives a cursor that is fixed in the world rather than to the head, so turning the head does not move it. The cursor is a ray from the head through a cursor point, and it lands on whichever panel lies in its direction at any depth. A user moves the cursor from a near panel to a far one without matching their depths.

On a panel, the cursor point is held in the panel's pixel coordinates, and mouse motion moves it at a pixel gain like a desktop pointer, independent of the panel's distance and angle. Leaning, or another interactor moving the panel, carries the cursor with the panel. Off panels, the cursor point is held as a direction in the workspace frame, and mouse motion turns it at an angular gain. The cursor's depth off panels is the depth of the panel it last left. Its position is continuous across a panel edge; only its gain changes. Each frame, the cursor re-anchors to the first surface that its ray hits, so a popup or panel that comes between the head and the cursor's panel receives hover and presses.

While the cursor carries a drag payload, such as an application pulled from the launcher in [#20](https://github.com/philpax/lunette/issues/20), the cursor's depth binding changes the cursor's depth, so a user places the payload in empty space. A grabbed panel's depth belongs to direct grab instead. The cursor recenter binding moves the cursor to the head's forward direction.

The cursor plugin's configuration chooses an appearance policy for each kind of target: window panels, monitor mirrors, and toolkit panels. The default draws the cursor image that the target requests. For window panels that is the image the client set for the seat. For monitor mirrors it is the host cursor shape from capture metadata where the capture source provides it; otherwise the host cursor embedded in the captured image is shown and the plugin draws no cursor of its own. The other policies draw a fixed lunette cursor, or, for monitor mirrors, always show the embedded host cursor. The configuration also sets the cursor's angular size, colour, and outline. The plugin draws exactly one cursor. A host cursor embedded in a monitor mirror's captured image is part of that image, not a second cursor. A cursor that hops between panels without crossing empty space, in the manner of visionOS, is an alternative cursor plugin.

### Mirror passthrough

An application that locks the host pointer, such as a game, Blender during a continuous grab, or a nested virtual machine, reads relative motion and keeps the host cursor in place. The cursor's pixel mapping sends absolute positions, which such an application cannot use. While the cursor is over a monitor mirror, the mirror passthrough binding starts mirror passthrough. The cursor plugin hides lunette's cursor and sends raw relative mouse motion and every key to the host desktop through host injection, as a KVM switch does. The host cursor in the mirror's image shows where the input goes.

Only the native capture toggle and the binding that ends mirror passthrough stay with lunette. Mirror passthrough is the most specific binding context, and the binding that ends it is the only binding in it, so it shadows every other mouse and keyboard binding, and it precedes key routing and the bindings broker. Controllers and hands keep their bindings, because mirror passthrough concerns only the mouse and keyboard. The ending binding is reserved within mirror passthrough, so no plugin binding can take its input. Ending capture also ends mirror passthrough, because the host desktop then receives the devices directly. When mirror passthrough ends, lunette's cursor reappears where mirror passthrough started, so the user resumes from a known position.

Relative injection needs a uinput device with relative axes or a Wayland virtual pointer on Linux, and `SendInput` on Windows. A Linux host where neither is available reports mirror passthrough as unavailable, and on Windows User Interface Privilege Isolation limits mirror passthrough as it limits other injected input, as [Relative injection](../native/host-desktop.md#relative-injection) states. The [mouse pointer](../../../lua/lunette-plugins/input/mouse-pointer/README.md) owns the binding, and the [bindings reference](../../users/bindings/desktop/mouse-pointer.md) gives its input.

### Coarse manipulation

The mouse cursor uses direct grab: dragging a titlebar moves its panel under the facing policy at the panel's distance. Bindings with the lunette modifier extend this without requiring the titlebar:

- A modifier drag with the primary button moves the panel under the cursor, following the window manager convention.
- The wheel changes a grabbed panel's depth, and the modifier with the wheel changes the depth of the panel under the cursor without grabbing it.
- The grab rotate binding, a modifier drag with the secondary button, rotates the panel: horizontal motion turns it about the workspace frame's up, and vertical motion pitches it about its horizontal axis.
- The grab scale binding, a further modifier chord with the wheel, scales the panel.
- Dragging a frame edge or corner resizes the content.

During every session that the mouse drives, the mouse precision modifier reduces the cursor's gain, and the increment modifier quantises, matching Blender's conventions. The cursor plugin owns the mouse precision modifier, because the laser's gain pipeline does not cover the cursor. The session holds key routing, so these modifiers reach it and not the focused window. Inside the session, its gesture bindings match while the lunette modifier is still held, so a modifier drag continues with the wheel as its depth axis and starts no second session. The menu control on a window panel's titlebar or in a toolkit panel's header band opens the panel's context menu for every input method, so the adjust, face, and other context menu actions reach every panel by controller. The secondary button on a titlebar also opens it for the mouse. A long press does not open it, because a press held still at the start of a titlebar grab would otherwise open the menu instead of moving the panel.

### Precise manipulation

The keyboard chords plugin follows Blender's modal transform conventions. The transform move, transform rotate, or transform scale binding starts a session on the selected target, or on the panel under the cursor when nothing is selected. The session requests key routing. Mouse motion drives it; an axis key constrains it to that axis, and pressing the same axis key again switches between the target's axes and the workspace frame's axes; an axis key with the plane modifier constrains it to the plane that excludes that axis; typed digits set an exact value; the commit binding or the primary button commits; and the cancel binding or the secondary button cancels.

With a selection, the nudge bindings move the selected target by one increment within its plane or in depth. Consecutive nudges on one target extend one live session, which commits once the coalescing interval passes without another nudge and enters the undo history as one entry, as [Order and coalescing](#order-and-coalescing) describes.

### Use

The cursor gives coarse use by moving between panels and fine use by pointing in pixels on a panel. The menu binding opens the wrist menu's action list in front of the user, so every action that the wrist menu offers is reachable from the keyboard and mouse. Text reaches the focused route from the physical keyboard.

## Bindings

Every binding a plugin acts on is registered with the bindings service with a stable id, a description, the context in which it applies, and its input for each input method. A binding is an input that triggers an action without a visible control, including the generic press on content. Pressing a button, a menu item, or the menu control is not a binding, because the control shows its own action. The [contract guarantees](../../../lua/lunette-contracts/docs/manipulation.md#bindings) state the rules; the main ones shape this design.

A binding's input is its control, its gesture, its modifier set, and the class of surface it lands on: content, a titlebar, a frame edge, a handle, or empty space. Two bindings conflict only when all of these overlap in the same context, so one button can grab from a titlebar and press content. A context is active for the input methods that its holder names, so a controller grab does not take the mouse's bindings. A binding in a more specific active context shadows every binding of its input method on the same control and hand in a less specific one, whatever the gesture, while conflicts compare gestures. The increment hold during a controller grab therefore keeps the hide panels double-tap of the same button from hiding the panels and ending the grab, and the two bindings still coexist. From most to least specific, the contexts are mirror passthrough, a live session that holds key routing, a live session, a grab, carrying a drag payload, a selection, a focused control, and always. Controller traversal of toolkit panels applies only while the hand's ray points at no surface and no session is live, so the face buttons and the thumbstick serve pointing and manipulation whenever the ray rests on a panel.

Recovery bindings, such as the default appearance binding and the native capture toggle, are reserved, and registration refuses a binding that overlaps their exact inputs. The reservation covers the reserved gesture, not the whole control, so a held modifier does not collide with a reserved tap of the same key. The safe mode bindings are reserved only within safe mode, the binding that ends mirror passthrough is reserved only within mirror passthrough, and a recovery binding that configuration disables keeps its input reserved. Desktop composition order decides a conflict: the earlier entry's binding wins, and the later entry's binding is refused and reported. Registration time never decides a conflict, so a reload cannot change which binding wins. Controller bindings name the lower and upper face buttons of each hand rather than profile-specific button names. A controller profile without face buttons, such as Vive wands, maps the face-button roles through the laser's configuration. The native layer reports its bindings under the pseudo-entry ids `native/capture` and `native/safe-mode`.

## Hands

A pinch on content presses and drags, as a controller's trigger does. A pinch on a titlebar grabs the panel along the pinch ray. A pinch on a frame edge or corner resizes the content through the [handles](#handles), as every input method does. A grasp grabs a target within reach anywhere on a grabbable panel, with the grab sphere that [#69](https://github.com/philpax/lunette/issues/69) specifies.

A hand scrolls by a pinch drag where the content claims drag-to-scroll, as toolkit scroll containers do through the gesture claims of #69, and through visible scroll controls elsewhere. Window and monitor panels receive no touch from a hand, so a pinch drag on a Wayland client's content is a pointer drag, which selects or drags rather than scrolls. Scrolling a Wayland client by a hand drag needs the touch bridge, which remains deferred, as [Input](input.md) records. A hand therefore scrolls a window through the window's own visible scroll controls.

A grasp within reach follows the hand's full pose at full gain, as a held object does. A pinch grab beyond reach uses the facing policy and the gain pipeline, and the target's distance follows the hand's distance from the head, scaled by their ratio at the start of the grab, in the manner of HOMER, which [Research](research.md#manipulation-research) records. A small movement of the hand towards or away from the head therefore moves a distant panel a long way.

Two pinching hands on one target scale it by the change in distance between them and turn it about the workspace frame's up by the rotation of the line between them. Fine control comes from speed-based gain on the pinch ray, and from the gizmo, the handles, and the inspector, which work through the pinch ray and fingertip poke like any other control. Hand mappings are verified only under fake XR, so headset trials with hand tracking can revise them. The [bindings reference](../../users/bindings/README.md) records the hand gestures beside the controller bindings.

## Verification

Lua tests under fake XR cover session start, constraint order, constraints and assists, commit, every cancellation reason with its revert of the changed components, the commit on tracking loss, undo and redo with a client that commits a different size, the refusal of undo after another writer changes a target, the history's schema validation on record and on apply, a refused entry that stops undo, a handler error that becomes a refusal, entries that survive a plugin restart and stay refused until their handler registers again, a source reload that clears the history, the removal of a closed subject's entries, consecutive nudges and wheel notches that commit one session after the coalescing interval, the frame cancellation on a runtime origin change made outside lunette, mirror passthrough shadowing every other mouse and keyboard binding and ending when capture ends, key routing during keyboard and mouse sessions, the facing policy with a reclined frame and near the frame's up axis, alignment snapping, binding conflicts decided by composition order across a reload, and each mechanism's mapping from input to proposed state. Rust tests drive host input capture through a fake capture source, including the stall release under paused time, release when the XR session stops being visible, no release when it only loses focus, the start refusal, release on a host screen lock, a session switch, and sleep, and the device selection, including exclusion of every lunette instance's injected devices. Rust tests also drive relative injection through a fake HID provider, including the report that relative injection is unavailable when a Linux host has neither relative path. The desktop window remains an input source for the simulator, so mouse and keyboard mechanisms run there without capture.

Headset trials tune the gain pipeline, the reach threshold, the snapping thresholds, and the cursor gains, and record the tuned values with the plugins that own them.
