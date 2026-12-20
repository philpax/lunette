# Input

Consumers and replacement providers preserve these frame, focus, and pointer guarantees. [Contract declarations](..) own service versions and shapes; [native input](../../../docs/development/native/input.md) owns seats and sinks.

## Keyboard routes

Focus holds one route to a native sink and optional seat, or a local receiver. Targets belong to their caller's owner. Replacing focus changes the route; blur or disposal clears it without restoring an older route. Hover is independent. Omitted seats use the default, and authority comparisons use stable native identities.

Lua routing and native seat focus are separate. A window target takes its seat's authority; switching seats leaves earlier native focus until its target withdraws it. Disposing an old target cannot clear a later target's authority. A local route withdraws the preceding window authority; host sinks cannot change host-compositor focus.

When the panel registry is available, a locked panel denies every routed focus request for its sink. Locking releases held keys and modifiers and withdraws all matching native seat authorities, including routes no longer current. Distinct monitor sinks retain independent eligibility even though host keyboard delivery shares the host desktop. Unlocking restores no route. Direct native callers and physical input handled by the host desktop are outside this policy.

Delivery selects one target and route revision. Route changes stop the operation without forwarding to the replacement. Re-entrant delivery is refused, and unhandled input never falls through to another target. Callback failures report an error. Delivery is not transactional; native text may deliver a prefix before refusal.

Key releases and modifier clearing go to the original sink and seat on reset, route loss, or source disposal. A refused or raising inverse blocks later delivery from that source, preventing stuck keys from being transferred to a new route.

### Virtual activations and committed text

Virtual sources send evdev activations with explicit modifiers, either as a complete press and release or as a held press that lasts until its release. A held key on a native route stays down at the sink, and the application repeats it from its seat's repeat policy. A held key on a local route repeats through the focus provider with the same policy, each repeat marked as one, until its release, a reset, the source's next operation, or a route change. Only virtual sources hold keys. A local receiver gets the key first, then printable fallback text only if it declines and the route is unchanged. Command chords and control characters have no fallback; Right Alt remains distinct as AltGr. Translation uses the target's live keymap seat, the most recently focused live native seat, or the first live seat. Without one, there is no translated text.

Physical keys and committed text stay separate. Local receivers get no physical-key text fallback. Native printable keys defer to committed text unless they form a command chord. Native window text refuses characters its seat keymap cannot represent.

### Physical input batches

Keys and text until the next update share a batch. Batch observers run before update, binding, and delivery handlers, so physical sources record the route revision before bindings can change focus. The frame provider translates each key once. Physical modifier snapshots are optional when the backend cannot report them; text uses modifiers held at its callback.

A route transition invalidates remaining committed text even if focus returns to the same target. A consumed binding, command chord, consumed or failed or refused key, failed or refused text, or source release blocks the batch's remaining text. A modifier key that the bindings broker withholds blocks nothing, because a modifier commits no text; the broker forwards it to delivery under the batch current at that time. The block ends at the next update and does not block later keys. LÖVR does not correlate text with a preceding key, so a whole batch is suppressed to avoid stale text reaching a replacement route or source; unrelated later text can be discarded.

### Key routing order

Physical key and text events, from the desktop window and from host input capture alike, follow one order:

1. While mirror passthrough applies, the [mouse pointer](../../lunette-plugins/input/mouse-pointer/README.md) receives each key press and text event first. It consumes the binding that ends mirror passthrough and sends every other captured key to the host desktop through host injection, and no press or text event reaches the later steps. It holds back a modifier of the ending chord until the next key shows whether the chord follows, or until the modifier is released alone, so the host desktop receives no part of the chord. A key pressed during mirror passthrough is released on the host desktop, even after mirror passthrough ends. [Mirror passthrough](../../../docs/development/ui/manipulation.md#mirror-passthrough) records the reasons.
2. A live session that holds key routing, which includes every session that the mouse starts, receives each key press and text event before the later steps and consumes it, including events it does not handle, as [Manipulation](manipulation.md#key-routing) states. It also consumes the releases of the presses it consumed. A release whose press went to another sink still goes to that sink, as [native input](../../../docs/development/native/input.md#drag-and-drop) states. While such a session is live, no press or text event reaches the later steps, except that a press of a key other than a modifier commits a coalescing session that holds key routing, such as a burst of wheel notches, and then follows the later steps. When the session ends, a key that it consumed and that is still held produces no press in the later steps.
3. The bindings broker, in the binding phase, consumes only the chords that a plugin binds and forwards every other chord, including unbound chords that use the lunette modifier. It withholds a pressed modifier only while a bound chord in an active context could still match, and only until the next key shows whether the chord is bound; an ordinary modifier chord that no binding begins with is forwarded without delay. A bound chord is consumed whole, so the focused route never receives a stray modifier press or tap. An unbound chord, or a modifier pressed and released alone, is forwarded in its original order. The broker also withholds a pressed modifier that begins a bound mouse gesture, so a lunette mouse gesture never forwards a stray modifier tap.
4. The delivery phase sends the remaining events through the focused route.

The native capture toggle is outside this order. The native layer recognises it before Lua dispatch, as [host desktop](../../../docs/development/native/host-desktop.md#activation-and-release) states.

The passthrough binding makes the broker forward the next chord or mouse gesture unchanged, even when a plugin binds it. No modifier is withheld until that chord or gesture comes, and no mouse and keyboard binding applies while the forwarded mouse gesture lasts, so the mouse pointer delivers it to the content under the cursor with the modifiers held. A chord that both lunette and a nested window manager in a monitor mirror bind therefore still reaches the nested window manager. The [bindings reference](../../../docs/users/bindings/README.md) names the lunette modifier and the passthrough binding, and [Key routing](../../../docs/development/ui/manipulation.md#key-routing) records the reasons for this order.

## Surface pointer delivery

Hover and capture are separate. Native sinks receive native input; sinkless surfaces receive Lua events. A pointer and button capture the pressed surface through movement and release, even when another surface is hovered. Picking uses bounded coordinates; captured drag projection may be unbounded. Events are read-only snapshots, and scroll already includes pointer scaling and inversion.

Locked panel content remains an occluding hit target, but receives no hover, motion, button, or scroll delivery through the pointer service, including explicit `hover` and `setButton` calls. Locking releases retained native buttons and window hover immediately; held buttons need a release before another press. The host cursor cannot be withdrawn, so leaving monitor content ends the Lua hover without moving or hiding the host cursor. The separate titlebar stays interactive, and the panel remains offered as its grab target.

Tracking loss, pointer or surface withdrawal, provider replacement, hidden panels, disabled or removed controls, and a pointer joining a session as an interactor cancel affected gestures. Cancellation never activates a control. A pointer that joins a session cancels its Lua captures before the target moves. Its native pressed sinks stay pressed until the physical button is released, and that release goes to the sink that received the press, because a Wayland pointer has no cancellation and a client treats an early synthetic release as an activation. A held button cannot start another gesture until released; after tracking loss, all buttons stay blocked until a tracked sample reports all up. Recovery is private to each pointer.

A surface can answer `triggerGrabs` at the current hit coordinates before a primary-button press. The query returns a boolean and does not depend on a preceding hover event. Delivery stops if the query withdraws the pointer or kills the surface. This replaces the `triggerGrabbable` flag; replacement providers implement the query rather than updating a flag during pointer delivery. The declarations version the affected capabilities because their public types carry surfaces.

A surface can also answer `triggerDrags` at the current hit coordinates. It reports whether a primary-button press there begins a drag on the node that would capture it, such as a slider or an angle dial. A claim belongs to the node that declares it, so a control inside a scrolling ancestor does not inherit the scroll container's drag. A laser leaves its ray live for a pull that begins on such a control, because locking the ray would hold the control still; a pull that begins elsewhere still locks. The surface's optional `curve` and `curveAxis` describe its shape where it has a cylindrical surface, so an attached panel can sit on the target's edge.

Vibration uses the callback supplied by the pointer's creator and returns false when none exists. Providers must not infer controller ownership.

A pointer's captures move to another surface only through `transfer`, which delivers no release or cancel; the receiving surface sees the press's later motion and its release. Press observers run when any button goes down, before the pressed surface receives the press, with the pressed surface or nil for a press on nothing or on a native sink. A hand reported near stands its idle ray down: the ray delivers no hover, presses nothing, and draws nothing until no owner reports the hand, and a ray that holds a button or drives a session keeps working until it is idle for a frame. Near reports and press observers end with their owners.

## Frame dispatch

Update phases run `input`, `scene`, `pointing`, and `overlay`; drawing adds `feedback` last. Pointing therefore uses current scene poses, and feedback draws after UI. Within a phase, ascending order precedes registration order. Key and text dispatch runs `binding` before `delivery`; true consumes the event. Mouse movement, button, and wheel events reach mouse handlers in registration order and cannot be consumed. Quit handlers cannot veto quit.

Every key, text, and mouse event names its source: the desktop window or host input capture. Window events arrive while the desktop window has input, and captured events arrive while capture is active, whichever host window has focus. Captured events pass through the same phases and handlers as window events, so bindings, physical routing, and the cursor handle both without a separate path. The desktop window remains a source for the simulator. Key dispatch reports presses only. The frame's key state answers whether a key is held in the desktop window or through capture, so a handler that reads releases from it, such as the bindings broker, key routing, or a mouse gesture that reads its modifiers, sees captured releases as it sees the window's. When capture ends, for any reason, the key state stops reporting the keys that capture held, because their releases go to the host desktop, so no handler keeps a captured key held. [Host desktop](../../../docs/development/native/host-desktop.md#input-capture) owns capture and its release guarantees.

Each handler and surface offer has a protected call. Raising key or text handlers consume nothing; invalid or raising offers contribute no surfaces. The [frame provider](../../lunette-plugins/session/frame/README.md) owns callback installation.

## Drops

A session that moved a surface publishes a drop when it commits, which is its [drop phase](manipulation.md#hover-and-drop-phases), and a cancelled session publishes none. A provider that carries surfaces emits a drop before clearing the carried surface, so listeners can inspect it. A panel-backed surface includes its panel kind and source for resolution. Desktop placement memory listens to drops rather than interaction internals.

## Known gaps

Virtual translation has no dead-key or compose state. Local receivers have no IME or preedit protocol. Update-bounded physical batches can discard unrelated text after invalidation.
