# Input

Consumers and replacement providers preserve these frame, focus, and pointer guarantees. [Contract declarations](..) own service versions and shapes; [native input](../../../docs/development/native/input.md) owns seats and sinks.

## Keyboard routes

Focus holds one route to a native sink and optional seat, or a local receiver. Targets belong to their caller's owner. Replacing focus changes the route; blur or disposal clears it without restoring an older route. Hover alone changes no route; a policy can follow it, as [Focus that follows the mouse](#focus-that-follows-the-mouse) states. Omitted seats use the default, and authority comparisons use stable native identities.

Lua routing and native seat focus are separate. A window target takes its seat's authority; switching seats leaves earlier native focus until its target withdraws it. Disposing an old target cannot clear a later target's authority. A local route withdraws the preceding window authority; host sinks cannot change host-compositor focus.

When the panel registry is available, a locked panel denies every routed focus request for its sink. Locking releases held keys and modifiers and withdraws all matching native seat authorities, including routes no longer current. Distinct monitor sinks retain independent eligibility even though host keyboard delivery shares the host desktop. Unlocking restores no route. Direct native callers and physical input handled by the host desktop are outside this policy.

Delivery selects one target and route revision. Route changes stop the operation without forwarding to the replacement. Re-entrant delivery is refused, and unhandled input never falls through to another target. Callback failures report an error. Delivery is not transactional; native text may deliver a prefix before refusal.

Key releases and modifier clearing go to the original sink and seat on reset, route loss, or source disposal. A refused or raising inverse on a live target blocks later delivery from that source, preventing stuck keys from being transferred to a new route. A target that has gone holds nothing back: its seat or the host still takes the release.

### Virtual activations

Virtual sources send evdev activations with explicit modifiers, either as a complete press and release or as a held press that lasts until its release. A held key on a native route stays down at the sink, and the application repeats it from its seat's repeat policy. A held key on a local route repeats through the focus provider with the same policy, each repeat marked as one, until its release, a reset, the source's next operation, or a route change. A local receiver gets the key first, then printable fallback text only if it declines and the route is unchanged. Command chords and control characters have no fallback; Right Alt remains distinct as AltGr. Translation uses the target's live keymap seat, the most recently focused live native seat, or the first live seat. Without one, there is no translated text. Native window text refuses characters its seat keymap cannot represent.

### Physical keys

A native target, a window or a host sink, receives each physical key as a press that lasts until the user releases the key, focus leaves, the target goes, or the source ends, and the release goes to the sink that received the press. A key held while focus moves is not pressed on the new target. Repeats are not presses, because a native target repeats held keys itself. The target composes text from the keys, so layouts, dead keys, and shortcuts are its own, and committed text goes only to local receivers.

Modifiers follow the user rather than the route. Before a key other than a modifier reaches a native target, the source presses on it every modifier that the user holds then, so a chord whose modifier was pressed before the focus moved is whole. A physical mouse button or wheel movement leads the held modifiers onto its sink in the same way: onto a host sink wherever keyboard focus is, and onto a window once it holds focus, which a mouse press gives it before the button. The source brings a window seat's Caps Lock and Num Lock to the state that the host event reports; the host desktop keeps its own.

A host sink receives captured keys only. The desktop window's input already reaches the host desktop, and injecting it again would return it to the window.

A local receiver gets each key, its repeats, and the text that the key types. The text of a key belongs to the press: it is dropped when a binding or the receiver took the key, when the key forms a command chord, or when the route changed since. Repeats end with the route in the same way. Text without a key in the same update, such as an input method's, reaches the current route.

### Key routing order

Physical key and text events, from the desktop window and from host input capture alike, follow one order:

1. A live session that holds key routing, which includes every session that the mouse starts, receives each key press and text event and consumes it, including events it does not handle. Escape cancels it, as [Manipulation](manipulation.md#key-routing) states. A press of a key other than a modifier commits a coalescing session that holds key routing, such as a burst of wheel notches, and then follows the later steps.
2. The bindings broker, in the binding phase, takes the leader and the chords that plugins bind, and leaves every other key.
3. The delivery phase sends the remaining keys to the focused route.

The repeats and the text of a key follow its press, so a key that a session or a chord consumed produces nothing in a later step, even when it is still held after the session ends. Every handler hears every release, and acts on the keys it took. A key pressed before a session started is therefore released where it was pressed.

The native capture chord is outside this order. The native layer recognises it before Lua dispatch, as [host desktop](../../../docs/development/native/host-desktop.md#activation-and-release) states.

### Focus that follows the mouse

The interaction service answers what lies under a pointer through `under`: the surface, the panel that it stands for, and whether the point is on the panel's frame or on content. Every consumer that acts on what the mouse cursor is on reads this one answer. A surface tells its frame from its content through `frameAt`: a titlebar, a toolkit panel's header band, a resize frame, and a gizmo are frame. A hidden cursor answers with where it rests. A fresh query asks the pointer to pick from current geometry before hover updates, such as after a workspace switch.

`onMotion` reports that the user moved a pointer, once an update has found what lies under it. A surface that comes under a still pointer is not motion, and neither is a turn of the head. Motion during a held button or a session is reported once that ends.

A target takes focus through `follow` when a pointer moves onto it. The local receiver that it takes focus from is suspended: it hears no blur, keeps what the user left in it, and keeps the virtual keyboard in place. It hears no focus when `follow` gives focus back. The suspension ends when the receiver blurs or ends, and when any target takes focus other than through `follow`. A surface whose content takes keys without a sink offers `followFocus`, which refuses while the content takes no input. A toolkit panel and the overlays opened from it count as one panel, so focus stays with whichever of them has it.

### Claims on the keys and the mouse

A plugin claims the keys or the mouse through the bindings service's `claims` operation, and the first claim in composition order decides. The desktop's [keyboard focus policy](../../lunette-plugins/input/keyboard-focus/README.md) makes them from what lies under the cursor.

- While the host desktop has the keys, every key goes there, chords with the lunette modifier included, and the broker takes only the leader. While it has the mouse, no lunette gesture takes a button or the wheel, wherever keyboard focus is.
- While lunette has the keys, bound chords run without the leader, and every other key, a modifier alone included, reaches no target. The focused target keeps its focus and receives the releases of the keys that it holds.
- Without a claim, bindings take what they match, and the rest goes to the focused target.

A payload that the mouse carries is lunette's, so no claim takes the mouse then.

### The leader

The leader is one chord, which the bindings entry's settings choose, and it is lunette's on every route. It arms the broker for the next chord or mouse gesture, as if the lunette modifier were held for it:

- A key runs the binding of its chord with the lunette modifier, whether or not the modifier is held. An unbound key and Escape are swallowed, and either one disarms, as a binding does once it has run. A modifier pressed alone neither disarms nor reaches the target.
- A mouse press that begins a lunette gesture keeps the broker armed until its release. A wheel step does so until the session that it steps commits. A press or a step that no gesture takes is swallowed and disarms.
- A binding that opts in to repeats keeps the broker armed for one second after each use, and the leader keeps it armed for as long as its key is held.
- The leader pressed again while armed goes to the focused target as an ordinary chord, unless lunette has the keys.
- The end of host input capture disarms the broker, whether or not a key is held then.

A plugin can spend a press of the leader itself through the `spendsLeader` operation. A spent press arms nothing and reaches no target. The mouse pointer spends the press that ends relative mouse mode.

A chord or a gesture that lunette takes reaches no target, whether or not it succeeds. [Refused gestures and chords](manipulation.md#refused-gestures-and-chords) states what follows a refusal.

### Withheld modifiers

The broker withholds a Super or a left Alt press, and any modifier pressed after it, while the leader or a lunette chord or gesture could still follow. A lunette chord or gesture spends the withheld presses, so the target receives no part of it. When the modifier is released with nothing in between, the target receives a tap, unless lunette has the keys by then. Any other key or gesture ends the wait, and delivery presses the held modifiers before it, so an unbound chord such as Super+Return reaches the target as Super down, Return down, Return up, and Super up. Ctrl and Shift alone are never withheld, because an application may read them as input of their own and a tap of either does nothing. A modifier withheld when its source ends reaches no target.

## Surface pointer delivery

Hover and capture are separate. Native sinks receive native input; sinkless surfaces receive Lua events. A pointer and button capture the pressed surface through movement and release, even when another surface is hovered. Picking uses bounded coordinates; captured drag projection may be unbounded. Events are read-only snapshots, and scroll already includes pointer scaling and inversion.

Locked panel content remains an occluding hit target, but receives no hover, motion, button, or scroll delivery through the pointer service, including explicit `hover` and `setButton` calls. Locking releases retained native buttons and window hover immediately; held buttons need a release before another press. The host cursor cannot be withdrawn, so leaving monitor content ends the Lua hover without moving or hiding the host cursor. The host has one cursor for every pointer, and each pointer that hovers a monitor sends it a position. A plugin that needs the cursor to stay, as relative mouse mode does, holds it through `holdHostCursor`. Only a pointer with a button down then moves it, so a press still lands where it points. The separate titlebar stays interactive, and the panel remains offered as its grab target.

Tracking loss, pointer or surface withdrawal, provider replacement, hidden panels, disabled or removed controls, and a pointer joining a session as an interactor cancel affected gestures. Cancellation never activates a control. A pointer that joins a session cancels its Lua captures before the target moves. Its native pressed sinks stay pressed until the physical button is released, and that release goes to the sink that received the press, because a Wayland pointer has no cancellation and a client treats an early synthetic release as an activation. A button held on a host sink or on a live seat is released even after its monitor or window has gone, because the host's mouse and the seat outlive them. A held button cannot start another gesture until released; after tracking loss, all buttons stay blocked until a tracked sample reports all up. Recovery is private to each pointer.

A pointing filter withholds pointer delivery without removing a surface from picking. The surface still occludes surfaces behind it, and gesture observers still receive its hits. An existing native press retains its release. [Selection](manipulation.md#selection) uses this filter to reserve pointing input without taking the grip grab.

An edge observer can take a primary press and track later samples from that pointer, including the release. A tracked press does not reach the content. The track ends on release, cancellation, the end of its owner, or when the observer stops tracking. Selection and direct grab use one track to distinguish a click from a drag.

A surface can answer `triggerGrabs` at the current hit coordinates before a primary-button press. The query returns a boolean and does not depend on a preceding hover event. Delivery stops if the query withdraws the pointer or kills the surface. This replaces the `triggerGrabbable` flag; replacement providers implement the query rather than updating a flag during pointer delivery. The declarations version the affected capabilities because their public types carry surfaces.

A surface can also answer `triggerDrags` at the current hit coordinates. It reports whether a primary-button press there begins a drag on the node that would capture it, such as a slider or an angle dial. A claim belongs to the node that declares it, so a control inside a scrolling ancestor does not inherit the scroll container's drag. A laser leaves its ray live for a pull that begins on such a control, because locking the ray would hold the control still; a pull that begins elsewhere still locks. The surface's optional `curve` and `curveAxis` describe its shape where it has a cylindrical surface, so an attached panel can sit on the target's edge.

Vibration uses the callback supplied by the pointer's creator and returns false when none exists. Providers must not infer controller ownership.

A pointer's captures move to another surface only through `transfer`, which delivers no release or cancel; the receiving surface sees the press's later motion and its release. Press observers run when any button goes down, before the pressed surface receives the press, with the pressed surface or nil for a press on nothing or on a native sink. A hand reported near stands its idle ray down: the ray delivers no hover, presses nothing, and draws nothing until no owner reports the hand, and a ray that holds a button or drives a session keeps working until it is idle for a frame. Near reports and press observers end with their owners. The ray of a controller that the user put down stands down in the same way, as the [laser provider](../../lunette-plugins/input/laser/README.md) describes.

## Frame dispatch

Update phases run `input`, `scene`, `pointing`, and `overlay`; drawing adds `feedback` last. Pointing therefore uses current scene poses, and feedback draws after UI. Within a phase, ascending order precedes registration order. Key, text, and mouse dispatch runs `binding` before `delivery`; true consumes the event. A key's repeats go only to the handler that consumed its press, and so does its text when that handler is in the binding phase. Release handlers run in the same phases, and none can consume a release. A before-key handler runs ahead of every press and release that the user makes, while the key state is still the one before it. The mouse pointer keeps motion, buttons, and the wheel until the pointing phase, and it delivers them from this handler when a key follows them within one frame, so a target receives them in order and with the modifiers held at the time, and the key goes where the cursor is by then. Quit handlers cannot veto quit. A captured key that LÖVR has no name for is named by its evdev code, as `evdev:99`, and its event carries the code like any other.

Every key, text, and mouse event names its source: the desktop window or host input capture. Window events arrive while the desktop window has input, and captured events arrive while capture is active, whichever host window has focus. Captured events pass through the same phases and handlers as window events, so bindings, physical routing, and the cursor handle both without a separate path. The desktop window remains a source for the simulator. The frame's key state answers whether a key is held in the desktop window or through capture. When capture ends, for any reason, the devices belong to the host desktop, so the native layer reports the end after the last captured input and delivers no release of what the user still holds. The frame then dispatches the releases of the keys that capture held, latest first and each marked as ended, because an ordinary release acts: a modifier released alone is a tap. No mouse event follows for a button that capture held, and its owner cancels the press on the change, because a release would activate what it pressed. [Host desktop](../../../docs/development/native/host-desktop.md#input-capture) owns capture and its release guarantees.

Each handler and surface offer has a protected call. Raising key or text handlers consume nothing; invalid or raising offers contribute no surfaces. The [frame provider](../../lunette-plugins/session/frame/README.md) owns callback installation.

## Drops

A session that moved a surface publishes a drop when it commits, which is its [drop phase](manipulation.md#hover-and-drop-phases), and a cancelled session publishes none. A provider that carries surfaces emits a drop before clearing the carried surface, so listeners can inspect it. A panel-backed surface includes its panel kind and source for resolution. Desktop placement memory listens to drops rather than interaction internals.

## Known gaps

Virtual translation has no dead-key or compose state. Local receivers have no IME or preedit protocol. LÖVR does not say which key typed a text event, so text that an input method commits in the same update as an unrelated key follows that key.
