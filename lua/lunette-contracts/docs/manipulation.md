# Manipulation

Mechanisms, consumers, and replacement providers preserve these session, selection, workspace frame, and binding guarantees. The contract declarations own signatures and versions: [interaction](../interaction.luau) for sessions, [selection](../selection.luau), [workspace frame](../workspace-frame.luau), [menu](../menu.luau), and [bindings](../bindings.luau). [Manipulation](../../../docs/development/ui/manipulation.md) records the design, its terms, and its rationale. The [bindings reference](../../../docs/users/bindings/README.md) owns every default binding. The [history guarantees](history.md) own undo and redo; [Undo and redo](#undo-and-redo) states how the interaction service takes part as a producer.

## Sessions

The interaction service owns sessions. A mechanism starts a session on a target, proposes states while the session is live, and ends it with a commit or a cancellation. A target has at most one live session. A group session also occupies its member targets, so overlapping sessions cannot move the same member. The owner that started a session can attach further interactors to it, as a two-handed grab does, and no other owner can. An owner attaches only interactors of the same kind as the interactor that started the session, so a mouse cannot join a controller's grab. The service refuses every session on a hidden target, and every session on a transform-locked target, including curvature and resize sessions; [Locks](../panels-and-ui.md#locks) states how a lock that engages during a session ends it.

### Constraint stages

Each proposed state passes through three groups of constraint stages, in this order, before the session applies it:

1. The constraints that the mechanism attaches to the session, such as an axis or a plane. The mechanism can change them while the session is live.
2. The stages registered with the interaction service, such as alignment snapping. Registered stages run in registration order, and registration follows desktop composition order, so the order is deterministic and a desktop patch controls it.
3. The target's limits, such as a minimum size, a client's size hints, or a fixed content size.

The target's limits run last, so no mechanism or registered stage produces a state outside them. A plugin registers a stage under its own owner, and the stage applies from its registration until its owner ends. A registered stage is the only way to restrict states across every session; the interaction service has no constraint hook.

A registered stage declares itself a constraint or an assist when it registers. A constraint, such as a stage that keeps panels upright, applies to every live proposal. An assist, such as alignment snapping, applies only within the subspace that the session's own constraints leave free, so it never moves a gizmo drag off the handle's axis. An assist also skips exact proposals: typed values, inspector entries, and nudges. Undo, redo, the revert of a cancellation, and the face action skip both kinds of registered stage and pass only through the target's limits.

Each registered constraint runs once per proposal, in composition order, so it holds against the stages before it but not against a later entry's assist: an assist registered after a constraint can move a state outside that constraint. Only the session's own constraints run again after each assist.

A constraint that a mechanism attaches declares what it leaves free in the workspace frame: the directions the position can move along, the axis the orientation can turn about, and the components it fixes. The session exposes the intersection of its constraints' declarations as its subspace, which changes when the mechanism sets new constraints, and an assist acts within that subspace. A constraint without a declaration leaves the subspace whole, so an assist can move a state off it; the constraint's own run after the assist then restores it.

A resize drag, such as a frame handle's, names the edges that it moves in its request, and the session exposes them, so an assist acts on those edges: alignment snapping meets a moved edge with the edges and centres of other panels, and increment snapping rounds the change of content size. The resize keeps the target's centre, so an assist changes only the content size.

A mechanism builds each motion proposal from its input and its own state since the session started, never from the state the target took. An assist may have moved the target to that state, and a small step proposed from a snapped state stays within the snap's reach, so the target could not leave the snap.

### Commit and cancellation

The session applies each constrained state to the target at once, so the target shows the result while the session is live. A commit keeps the applied state, and the interaction service records an entry for it in the history, as [Undo and redo](#undo-and-redo) states. A cancellation restores each component of the target's state that the session changed, such as its pose or its content size, to its value at the session's start, unless the target no longer exists. It leaves the components that the session did not change, so it does not reverse a change that a layout, a rule, a restore, or the client made during the session. The mechanism that started a session receives its commit or its cancellation reason while its owner lives.

Every cancellation carries one reason from a closed set:

- user: the user cancelled the session.
- frame: the [workspace frame](#workspace-frame) changed, or the runtime origin changed outside lunette.
- target: the target was closed or destroyed.
- hidden: the target was hidden, such as by a workspace switch or the hide panels action.
- source: the input source that drove the session ended, such as host input capture releasing during a session that the mouse or the keyboard drives.
- owner: the mechanism that started the session stopped.

A replaced interaction provider has no reason of its own. The runtime stops every mechanism that requires the provider before the provider stops, so each of their sessions ends with the owner reason, and no mechanism outlives the provider to receive another.

The [interaction contract](../interaction.luau) names the reasons, and no other reason exists.

### Interactor loss

An interactor that loses tracking for no longer than a short grace period leaves its session live. When the only remaining interactor of a session loses tracking for longer, the session commits at its current state, so the target stays where the user last placed it. Tracking loss never cancels a session, and an explicit cancellation still reverts.

When one interactor of a session with several releases or loses tracking beyond the grace period, the session continues with the remaining interactors. The mechanism rebases its mapping on them, so the target does not jump. A two-handed grab therefore continues as a one-handed grab.

Host input capture that releases during a session that the mouse or the keyboard drives cancels that session with the source reason. A session that the keyboard drives is one that holds key routing. [Host desktop](../../../docs/development/native/host-desktop.md#activation-and-release) lists the releases.

### Key routing

A mechanism can request key routing when it starts a session. Every session that the mouse starts requests it, so the modifiers held during a mouse gesture reach the session and never the focused route. While that session is live, it receives every key press and text event before the bindings broker and the focused route, as the [key routing order](input.md#key-routing-order) states. The session consumes the presses and text it receives, including events it does not handle, so no key typed during a keyboard transform or a mouse drag reaches the focused route. A session can pass a press on, which then follows the normal routing order with its repeats and its release. Direct grab passes on only the presses that a binding of the grab context takes, such as the chords that switch workspaces, so every other key stays with the session. Escape cancels the session with the user reason, for every mechanism alike, so a mechanism does not handle it. A key pressed before the session is still released where it was pressed. When the session ends, a key that it consumed and that is still held produces no press elsewhere, except that a held modifier leads a later key, as [Physical keys](input.md#physical-keys) states. At most one session holds key routing at a time, and the service refuses a key routing request while another session holds it, except that a coalescing session that holds it commits first, as [Coalescing](#coalescing) states. A press of a key other than a modifier also commits a coalescing session that holds key routing, and the press then follows the normal routing order, so a burst of wheel notches does not swallow a chord, such as the undo binding, or typing that follows it. A modifier press stays with the coalescing session, so a chord's modifier pressed during the burst does not end it. Key routing ends with the session. The native capture chord is outside key routing and always reaches the native layer, as [host desktop](../../../docs/development/native/host-desktop.md#activation-and-release) states.

### Refused gestures and chords

A gesture or a chord that a mechanism takes belongs to lunette even when it does nothing, because the target is under the transform lock, another session holds it, or there is no target. The content receives no part of it. A mechanism claims the edge of a gesture that it cannot act on, and a later observer, such as a handle under the cursor, can still take it. Until the button of a taken press is released, the pointer hovers and delivers no motion, button, or scroll to the content. A keyboard manipulation that does not start withholds the keys that would have driven it, and the button press that would have ended it, until a second passes without one, until Return, Escape, or a button would have ended it, or until a key that no manipulation takes.

The mechanism reports the refusal to the interaction service, which reads the reason from the target and shows it in one notification. A refusal for the same reason within a few seconds of the last shows none, so a user who keeps trying sees one notification.

### Hover and drop phases

A session publishes a hover phase while it moves its target and a drop phase when it commits. A hover phase follows each proposal that the session applies and carries the state its target took. The drop phase is the drop that [Drops](input.md#drops) describes, and it carries the target's state at the drop. A cancelled session publishes no drop, so a layout that offers slots during a hover withdraws them once the session is no longer live. A layout reads these phases to offer slots and to decide membership; a mechanism does not decide layout membership. [#71](https://github.com/philpax/lunette/issues/71) owns the layout policy.

A group has no surface of its own. On commit, the session publishes a drop phase for each remaining member. The drops service emits a drop for each of those members that has a surface. The arrangement store batches the placement changes and saves at the end of the update. It also flushes on quit and saves pending changes on unload.

A session that changed its target's content size while the client has not answered the request publishes its drop once the client answers it with a commit, whatever size that commit carries, or once the deadline passes, when the target stops waiting for the answer, as its history entry is recorded, so a listener that saves the arrangement saves the size the client committed. The mechanism that started the session hears the commit at once. A new session on the target publishes the waiting drop and records the waiting entry first.

### Coalescing

Consecutive nudges or wheel notches on one target extend one live session. Each step proposes a new state to that session, and the session commits once a short interval, the coalescing interval, passes without another step. A mechanism holds its session open while the input that steps it stays held, such as a nudge key whose repeats step it, and the interval then runs from the input's release, so a held key whose first repeat comes after the interval still gives one session. A burst of steps gives one session and one history entry. Commit publishes the drop phase for the single target or for each remaining member of a group. An undo, a redo, a request for another session on the target, a request for key routing while the coalescing session holds it, or a press of a key other than a modifier while it holds key routing commits the coalescing session first, and then proceeds. A burst of wheel notches with the mouse holds key routing, so a grab that the mouse starts on another panel at once is not refused for the rest of the interval. The history's coalescing key, which [Recording](history.md#recording) describes, remains available to producers whose changes are separate commits.

## Targets

A target is a window panel, a monitor mirror, a toolkit panel, or a toolkit node that claims `manipulate`. A target reports its state, its limits, the operations it supports, and whether it is live. Its state is its pose in the [workspace frame](#workspace-frame), its scale, its content size where it has content, and its curvature where it can bend: the curve and its axis together. A target whose owner keeps a change only on commit, such as a curve that a properties store saves, hears the components that a session changed when the session commits, including a session that applies an undo or a redo. A mechanism offers only the operations that a target supports: a monitor mirror scales and does not resize.

Scale keeps a target's content size, and resize keeps its pixel density. A session that scales a bent target keeps the angle that the target turns through: a proposal with a scale and neither a content size nor a curvature changes the curvature as well, and the commit, the cancellation, and the history treat it as a component that the session changed. A resize and a change of density keep the curvature. A window target's content size is its logical surface size, and its pixel density is measured per logical pixel, so a change of buffer scale, such as the [output scale plugin](../../lunette-plugins/scale/output-controller/README.md) makes with distance, changes neither the content size nor the target's size in metres. A resize of a window target issues a client resize request, and the target reports the size the client commits. The session, the undo history, and the target's size in metres follow the committed size, never the requested one. A toolkit panel resizes by reflowing its layout into the new layout size. [Scale and resize](../../../docs/development/ui/manipulation.md#scale-and-resize) records the reasons.

A toolkit node target belongs to a kind that claims `manipulate` and owns its own pose. The kind applies the proposed state itself. The UI host has no general per-node transform, so a node whose kind does not own a pose is not a target.

A single target that closes or is destroyed cancels its own live session with the target reason and leaves the selection. The interaction service reports the closure to the history service, which drops the target's entries, as [Closed subjects](history.md#closed-subjects) states, so a closed target never blocks undo. A single target that is hidden, such as by a workspace switch or the hide panels action, cancels its own live session with the hidden reason and leaves the selection. Its history entries are refused while it stays hidden. A refusal due to workspace membership names the other workspace, or identifies it as unnamed.

A group target represents distinct, visible, unlocked targets with poses. A group has at least two members unless the caller supplies an explicit pivot, which permits one member. A group cannot contain another group. It supports translation and rotation. It supports uniform scale when every member does. It has no content size, density, curvature, or surface. The group centre is the arithmetic mean of the members' pose origins. An explicit pivot is in the workspace frame and stays fixed as the session reference. At the start of each session, the group axes match the workspace axes and the group snapshots the members and their transforms. The session applies proposals relative to that snapshot. Rotation turns the members and their offsets about the centre, or about a pivot supplied when the group is created. Uniform scale uses the same pivot. The largest member width at the start of the session sets the group's reference width. Uniform scale multiplies the member scales and their offsets from the pivot by the change relative to that reference width, and each bent member keeps its angle. The most restrictive member limit applies to the whole group's scale.

A target that closes or becomes hidden drops out of a live group session. The other members keep the session's original transform reference. If no members remain, the session cancels. If a member becomes transform-locked, the group session commits at its current state and that member leaves the selection. A selection change does not add members to a live session. An assist that needs a single surface, such as alignment snapping, skips group targets. Increment snapping still applies to group motion proposals.

## Undo and redo

The interaction service is a producer for the [history service](history.md), which owns the history: its order, its bound, refusal, the removal of a closed subject's entries, and its [lifetime](history.md#lifetime) across a plugin restart and a source reload. The interaction service declares a manipulation kind, registers that kind's handler, and records an entry after each committed session.

A manipulation entry's subject is the target's stable identity, such as its placement key or its window identity, and never a handle. A target without a stable identity, such as a toolkit panel without a placement key, records no entry. Its values are the before and after values of only the components of the target's state that the session changed, and of the scale that a session gave with a changed content size, because the two together set the density. A resize entry is recorded once the client commits a size, or once a deadline passes, and holds the size that the client committed. Consecutive nudges or wheel notches on one target extend one live session, so they record one entry, as [Coalescing](#coalescing) states.

For a group commit, the interaction service records the eligible member changes in one grouped entry, under the members' stable identities. The group target has no history identity of its own. Undo and redo apply the recorded member changes without consulting the current selection.

The handler's check refuses a member change, with a reason:

- While the target is hidden.
- While the transform lock holds the target.
- While another session on the target is live.
- While a resize that an undo or a redo applied to the target waits for the client, up to the deadline.
- When the current value of the entry's components differs from the value that the entry expects, because a layout, a rule, a restore, or the client changed them after the commit. A scale and a curve compare within a tolerance far below any change a user makes, because a width computed from a content size and a density, and a toolkit panel's curve at its scale, can differ in their last place.

The handler's pending check holds every undo and redo, whichever producer's entry is next, while a committed resize of any target waits for its client, because that resize is the newest change and the history has not recorded it yet.

The handler applies an entry as a session that commits at once. The session passes through the target's limits, skips the registered stages, and publishes a drop phase, so an undone resize issues a client resize request and follows the size the client commits, and a layout observes an undone move. The interaction service records no entry for that session. Once the session's target settles, such as when the client answers an undone resize with another size than the one requested, the handler reports the state the target took, and the entry expects it when it applies in the other direction.

## Menu contributions

The panel context menu takes contributions through the [menu contract](../menu.luau), so a mechanism adds its actions without importing the owner of the titlebar. Direct grab contributes the face action, the selection provider contributes the adjust action, and the [history provider](../../lunette-plugins/session/history/README.md) contributes Undo and Redo, each labelled with the entry it would apply. The history provider also registers Undo and Redo as actions, which the wrist menu lists. A contribution to the context menu is a panel action, which runs on the panel that the menu opened for and answers per panel whether it appears and whether it is disabled.

The menu control on a window panel's titlebar or in a toolkit panel's header band opens the context menu for every input method, and a mouse binding on the titlebar also opens it. No long press opens the context menu, because a press held still at the start of a titlebar grab would otherwise open the menu instead of moving the panel.

## Selection

The selection provider holds the selected members and exposes a `toolTarget` for manipulation mechanisms. An empty selection has no tool target. With one member, the tool target is that member. With several members, it is a group target. A consumer that needs to know whether a particular panel is selected checks membership instead. Closed or hidden members leave the selection. A transform-locked target cannot join a group and leaves a group if locked after joining. A selection change notifies listeners.

Select all replaces the selection with the visible, eligible window panels, monitor mirrors, and movable toolkit panels. While a workspace provider runs, it takes only the members of the active workspace, which leaves out pinned panels and panels outside workspaces. A pinned panel can still join a selection on its own. Toolkit panels participate if their surface is selectable. The host offers nonessential, grabbable world panels as selectable. Select all skips transform-locked targets. The selection provider exposes the eligible set independently of current selection and resolves attached titlebars and frames to the panels they represent. An empty-space manipulation with an empty selection uses the same eligible set and leaves selection unchanged. Rotation and scale for that manipulation pivot about the head's position at the start. A manipulation of the selected group uses the group centre instead.

Mouse selection and direct grab share the click disposition. A release within the grab dead zone can select, toggle, or clear the selection. A press that crosses the dead zone becomes a drag and cannot also select on release. Selection starts no session and takes no keyboard focus. In Select panels mode, a pointing press on panel content toggles membership instead of reaching the content. The mode suppresses pointing delivery without removing the content from picking. It also withholds keyboard input from focused panel content. Exempt surfaces and the grip grab remain available. Exiting the mode leaves the selection unchanged.

The Adjust action in a panel's context menu replaces the selection with that panel and asks the [UI components service](../ui-components.luau) to open its Settings popup when that service is available. Other selection changes leave Settings alone. The inspector edits the popup's panel even if the tool target is a group. The Done action in the gizmo and in the inspector's Transform section clears the selection. Escape does not clear selection.

## Workspace frame

The workspace frame provider holds the frame that defines up, forward, and the origin of the workspace. The default frame is the runtime reference space's origin, with gravity up and -Z forward. By default the frame is gravity-aligned: its up is the runtime's up, and a recenter takes the head's yaw and position and keeps the floor height. With the lying-down setting enabled, a recenter takes the head's full orientation, so forward follows the head's view and up points towards the crown of the head, and places the frame's origin an eye height below the head along the head's up. The eye height is the head's height above the floor at the most recent gravity-aligned recenter, which the provider keeps with the frame, or 1.5 m before there has been one, so content placed for a floor origin lands around the head. A lying-down recenter samples the head after a countdown that the provider shows, and the frame changes then, while a gravity-aligned recenter is immediate. Changing the setting does not change the frame; it takes effect at the next recenter. The [workspace frame provider](../../lunette-plugins/session/workspace-frame/README.md) owns the recenter action, the runtime recenter setting, and the lying-down setting, and it persists both settings.

A recenter always resets the frame within lunette, on every runtime. Where the runtime supports recentering and the runtime recenter setting is on, the same recenter also moves the runtime's shared origin, gravity-aligned, and the provider then computes the frame relative to the new origin. The runtime origin stays gravity-aligned in every case, and only the frame takes the lying-down orientation. A change of the runtime origin made outside lunette, such as the runtime's own system recenter, moves every world panel with the origin, and neither the provider nor a consumer compensates for it. That change also cancels every live session with the frame reason and reverts it, as a recenter within lunette does. [LÖVR integration](../../../docs/development/native/lovr-integration.md#runtime-playspace-reset) owns the runtime mechanism.

The provider does not detect a reclining user, and a consumer does not infer the user's posture from the head's orientation. Without the lying-down setting, the frame's up stays gravity's up for a user lying on their back. [Workspace frame](../../../docs/development/ui/manipulation.md#workspace-frame) states what that user sees and why the lying-down setting is the remedy.

Every panel pose that a plugin supplies to the panels service or reads from it is relative to the frame, and the panels service converts it to runtime space for drawing and picking. When the frame changes, every world panel keeps its frame-relative pose and therefore moves with the frame. A consumer that needs up, forward, or the origin of the workspace reads it from the frame service, not from gravity or the head's orientation.

The frame persists across runs in its own versioned store, which the workspace frame provider owns. Every store that saves panel poses saves them relative to the frame in a versioned format, and its reader migrates poses saved in runtime space by treating the default frame as their reference. [Panel persistence](../../lunette-plugins/layout/persistence/README.md) owns the arrangement format, [placement memory](../../lunette-plugins/layout/placement-memory/README.md) owns its own format, and the [UI host](../../lunette-plugins/ui/host/README.md) owns its reading of earlier poses.

While no workspace frame provider runs, the panels service uses the last persisted frame, so panels keep their places through a provider outage. Replacing the provider is a frame change only when the replacement's frame differs from the previous value.

A frame change, or a change of the runtime origin made outside lunette, cancels every live session with the frame reason and restores the components that the session changed, because a state proposed in the old frame or against the old origin has no meaning after the change.

## Bindings

A binding is an input that triggers an action without a visible control, including the generic press of a pointer on content. Pressing a visible control, such as a button, a menu item, or the menu control, is not a binding, because the control shows its own action.

A plugin registers every binding it acts on with the bindings service, whatever the input method. A registration carries a stable id, a title of a few words, a description, whether the binding acts on a panel or on the session, the context the binding applies in, and the input that triggers it for each input method that has one: mouse and keyboard, motion controllers, and hands. It can also answer whether the binding would do something now, such as an undo while there is a change to undo. A list that shows the user what to press leaves out a binding that its owner does not offer or that a more specific context shadows. The answer changes neither when the binding applies nor what it does.

A plugin registers its bindings when it activates, independent of runtime state such as the first mouse movement or a connected device. The headless run that generates the bindings reference has no input devices, so a binding registered later is missing from the reference.

The bindings service executes the key chords it matches, under the [broker guarantees](../policy-services.md#brokers). A mechanism executes its other bindings itself, such as controller and hand inputs and the keys that its session receives through key routing, and registers them for inspection. A mechanism does not act on a binding that registration refused, whose context is not active for its input method, or that a binding of a more specific active context shadows. A mechanism that tracks a gesture over time, such as a double-tap, resets that tracking while its binding does not apply, so a tap made while the binding was shadowed never pairs with a tap after it. The generic press and scroll of the laser and the mouse pointer are the exception: the interaction service delivers them to whichever surface lies under the pointer, so a refusal of either is reported but does not stop that delivery. While no bindings provider runs, a mechanism acts on every binding it registers, so an outage never takes an input from its mechanism.

### Input identity

A binding's input is a control together with its gesture, its modifier set, and the class of surface it lands on. The gestures are a tap, a hold with its duration, a drag, and a double-tap. The surface classes are content, a titlebar, a frame edge, a handle, and empty space. Two bindings conflict only when they are in the same context and their controls, gestures, modifier sets, and surface classes all overlap. A held modifier key and a chord that includes that modifier on another key use different controls, so they do not conflict. A key lands on the keyboard focus rather than on a surface, so a key input has no surface class and overlaps every class; a key binding that acts on the panel under the cursor says so in its description. Holds of different durations overlap, because the longer hold passes through the shorter one.

### Contexts

A context is active for the input methods that its holders name, so a context that a controller grab makes active leaves the mouse and keyboard bindings alone. A binding in a more specific context that is active for an input method shadows every binding of that method in a less specific context on the same control and hand, with the same modifiers and overlapping surface classes, whatever the gesture. A hold in a session therefore keeps a double-tap of the same button from running while the session lasts. Conflicts and reservations still compare gestures, so a hold and a double-tap of one control do not conflict, and a reserved tap does not reserve a hold of the same key. From most to least specific, the contexts are:

1. A live session that a key chord started.
2. A live session that holds key routing.
3. A live session.
4. A grab.
5. Carrying a drag payload.
6. Select panels mode.
7. A selection.
8. A focused control.
9. Always.

Every context that a binding names is one of these. A binding that a more specific context shadows does not run while that context applies, and a binding applies only while its own context is active for its input method. The mechanism whose state makes a context apply holds it with the bindings service for the input methods that its state concerns. The keyboard chords hold the keyboard manipulation context while a manipulation that they started is live, so the keys that such a manipulation takes do not apply during a mouse drag. Direct grab holds the grab context for the input method of each live grab. The selection provider holds the Select panels mode context while the mode is on and the selection context while the selection is nonempty. The interaction service holds the session context for the input methods that drive live sessions, counting a session that the keyboard drives as the mouse and keyboard, and holds the key routing context for the mouse and keyboard while a session holds key routing. The UI host holds the focused control context for the mouse and keyboard while one of its panels holds session focus, and for controllers while a hand is also free to traverse. The payload context is the extension point for a plugin that carries a drag payload on the mouse cursor, such as the launcher in [#20](https://github.com/philpax/lunette/issues/20) carrying an application: such a plugin holds the payload context for the mouse and keyboard, and the mouse pointer then holds the cursor at a depth that its depth binding changes. An entry's own bindings never shadow each other, because its mechanism already decides between them, as direct grab tells a second controller's grip on the held panel from a grip that starts another grab. A binding that exists only in the desktop simulator or only in safe mode is in the always context, and it exists only while no XR session runs or only while lunette runs the compiled-in safe mode. The [bindings contract](../bindings.luau) describes each context, and inspection reports those descriptions.

A mouse and keyboard binding also gives way to the host desktop. While the host has the keys, the broker runs no chord, and while it has the mouse, no binding with a mouse input applies, unless the leader has armed lunette. [Input](input.md#claims-on-the-keys-and-the-mouse) states both. A session's own bindings do not give way, because a live session holds the mouse and the keys.

Inside a live session, the session's gesture bindings match whether or not the lunette modifier is still held. A mouse grab started with the lunette modifier therefore takes the wheel as its depth axis while the modifier stays held, and no second session starts.

Controller traversal of toolkit panels applies to a hand only while that hand's ray points at no surface and no ray drives a session. The face buttons and the thumbstick therefore serve pointing and manipulation whenever the ray rests on a surface or a ray holds a panel.

### Reservation and conflicts

The leader and the recovery bindings are reserved. The recovery bindings are the default appearance binding, the native capture chord, and the safe mode bindings. A reservation covers the exact reserved input, including its gesture, and not every use of the control: a hold of a key does not overlap a reserved tap of the same key. The leader, the default appearance binding, and the capture chord are reserved in every context, and the safe mode bindings are reserved only within safe mode. Registration refuses a binding whose input overlaps a reserved input where the reservation applies, so no plugin removes the VR path to recovery. A recovery binding that configuration disables, such as the default appearance binding with the UI host's `appearanceChord` off, keeps its input reserved.

Registration refuses a binding that conflicts with another registration. Desktop composition order decides the conflict: the binding of the earlier entry wins, and the later entry's binding is refused and reported. When the earlier entry registers after the later one, as after a reload, the later entry's binding is withdrawn and reported as refused, so registration time never decides which binding wins. Shadowing across contexts is not a conflict.

A controller binding names the lower or upper face button of a hand rather than a button name from a controller profile. A controller profile without face buttons, such as Vive wands, maps the face-button roles through configuration.

### Native bindings and inspection

The native bindings, the capture chord and the safe mode bindings, are not plugin registrations. The native API reports them under the pseudo-entry ids `native/capture` and `native/safe-mode`, and inspection lists them with the plugin registrations. [Host desktop](../../../docs/development/native/host-desktop.md#activation-and-release) owns the capture chord.

Inspection lists every registration, every native binding, every refused registration with its reason, and each context with its description, and it invokes no callbacks. The service also tells a listener when the listing changes and when a context becomes active or inactive for an input method; a listener hears nothing while one of its owner's own effects ends. The [bindings reference](../../../docs/users/bindings/README.md) is generated from inspection, as [Build and development](../../../docs/development/build-and-development.md#bindings-reference) describes.
