# Input

The host accepts rays through the surfaces and interaction services, and tracked fingertip touch through its touch router. Keyboard and controller traversal form a separate focus channel. Kinds receive semantic events rather than implementing their own device polling. The [host contract](../../../lua/lunette-contracts/ui-host.luau) and [shared input guarantees](../../../lua/lunette-contracts/docs/input.md) own event types and routing contracts.

## Sources and interactors

Rays share the session's surface protocol with window and monitor panels. Controller rays, hand pinch rays, and the mouse cursor all reach the host as rays. A fingertip near a host panel reports its hand as near, so that hand's idle ray stands down. Different hands remain independent.

The mouse cursor is a world-locked ray from the head through a cursor point. [Manipulation](manipulation.md#cursor) specifies its projection, gains, and appearance, and the host treats it as any other ray. Host input capture takes the physical mouse and keyboard independently of the desktop window, and [Host desktop](../native/host-desktop.md#input-capture) specifies its sources and release guarantees. Captured events reach Lua through the same frame dispatch as desktop window events, as [Manipulation](manipulation.md#capture) describes, so the toolkit has no separate path for them.

The interaction service owns manipulation sessions, and the [manipulation contract guarantees](../../../lua/lunette-contracts/docs/manipulation.md) own their behaviour. A hand grabs a target by pinching, as [Manipulation](manipulation.md#hands) describes. The grasp of the grab sphere that [#69](https://github.com/philpax/lunette/issues/69) specifies is a separate interactor, which starts sessions through the interaction contract. Transferable gesture claims between nodes remain deferred in #69. The host has no registration API for interactor shapes or gesture claims.

## The interaction pass

The frame service orders scene updates before pointing. The host commits scheduled trees in its scene update. Ray delivery and tracked-touch updates then route against that committed tree. A component state change during pointing schedules the next scene update, not a post-delivery commit. [Architecture](architecture.md#data-flow) states the timing boundary.

## Arbitration

The near-versus-far rule stands down an idle hand ray while that hand is near a toolkit panel. A ray capture continues until its ordinary end; proximity does not transfer it to touch. A target has at most one live manipulation session, and only the mechanism that owns the session attaches further interactors to it, as [Manipulation](manipulation.md#sessions) describes. There is no general arbitration between poke points, grab spheres, and the gesture claims of nodes; [#69](https://github.com/philpax/lunette/issues/69) tracks that resolution.

Pick hooks and angular proximity queries remain deferred in [#70](https://github.com/philpax/lunette/issues/70). Assistance that selects a target a ray missed cannot rely on a public host proximity query.

## Surfaces

A host panel offers its visible surface for ray picking and converts surface coordinates to node hits. The host checks node bounds and clipping ancestors, preferring raised targets and then later siblings. The current protocol does not provide arbitrary interactor-shape registration or addressable custom hit items within a node.

Window and monitor panels use the surface interaction protocol, but the toolkit's fingertip router does not provide touch input to Wayland clients. A complete touch bridge remains open. A hand's pinch drag on a Wayland client is therefore a pointer drag, and a hand scrolls a client only through the client's visible scroll controls, as [Hands](manipulation.md#hands) states.

## Routing

A pointer targets the deepest eligible node. Kind handlers can call `base` to continue default processing and bubbling. Keys and text reach the focused node and can bubble to its ancestors. The host does not expose a DOM-style capture-phase handler or a gesture arena across the hit path.

Scroll events include the pointer's local position. This lets a canvas interpret scrolling around the cursor without polling device state. A callback or handler runs through the protected-call boundary so its error does not stop other panels.

## Gesture claims

A kind can declare a drag axis. After movement passes the threshold, the captured node receives drag events. That declaration does not compete with ancestor claims or transfer the press to a scroll container.

A toolkit node whose kind claims `manipulate` and owns the node's pose is a manipulation target, as [Targets](../../../lua/lunette-contracts/docs/manipulation.md#targets) states, and a session moves or shapes it through the target interface. The kind applies the proposed state; the host has no general per-node transform. Resolution between that claim and a drag axis or a scroll container on the same hit path belongs to the deferred model below.

[#69](https://github.com/philpax/lunette/issues/69) tracks the richer required model of claims between nodes. A slider inside a scroll box needs an unambiguous winner by movement axis. A drag-after-hold must leave immediate scrolling available before its hold completes. A transfer must cancel the previous target and preserve the press reference so raised controls do not jump in depth. These remain requirements, not current guarantees.

## Manipulation

[Manipulation](manipulation.md) specifies how targets move and change shape: sessions, mechanisms, the workspace frame, the precise tools, and the mouse and keyboard mappings. A toolkit panel is a target like a window panel, and it resizes by reflowing its layout, as [Presentations](presentations.md#world-panels-and-arrangement) describes.

A host panel answers `triggerGrabs` from the current hit coordinates before a primary-button press is delivered, so a grab from a trigger handle such as a titlebar does not depend on a preceding hover update. Attached chrome directs a grab to its target.

The [shared panel guarantees](../../../lua/lunette-contracts/panels-and-ui.md#locks) own the transform lock and the input lock. Under an input lock, the host still routes `lockFree` nodes, such as the header band, so the header's Settings control can unlock the panel.

## Semantic events

The host contract declares the current event union. It includes hover, press, release, activation, cancellation, drags, scrolling, changes, focus, keys, and text. It does not promise general hold progress, drag-and-drop sessions, analog-axis claims, or per-frame proximity records. A transform of a node by several interactors runs as a manipulation session on a node that claims `manipulate`, not as node events.

Dragging retains the captured node, but the host does not freeze that node's original layout frame. A consumer must not assume reflow leaves drag coordinates unchanged. Hover and press response are retained node state and do not require a component render.

## Capture and cancellation

A press captures the pressed node. Release activates only that node, only inside it, and only when the gesture has not become a drag. Cancellation never activates. The host accepts the primary ray button for node presses and allows one capture per node; it does not expose independent multi-button or multi-interactor captures on one control.

A pointer cancellation from the interaction service reaches a live captured node with its reason. Removing the node ends capture without a release or cancellation event to the removed node. A relayout or panel-pose change does not by itself cancel capture.

When a kind registration changes, the host remakes its nodes and matches replacements by path and kind name. Focus, matching declared state fields, hover, and the active press or drag carry to the replacement. A same-path, same-kind override therefore preserves capture, and release ends the gesture on the remade node. Unmatched removed nodes do not keep capture.

The interaction service owns tracking-loss cancellation and held-button quarantine. A manipulation session has its own closed set of cancellation reasons, which the [manipulation contract guarantees](../../../lua/lunette-contracts/docs/manipulation.md) own. The host adds no reasons to either set.

## Near touch

Touch uses physical distances and hysteresis. Entry from the front arms a poke. Contact past the activation depth presses, recoil releases, and movement back towards the surface re-arms a repeated press. A short tracking loss retains the gesture; after the grace period the router cancels it and requires front entry again. These rules prevent jitter or reacquisition inside a panel from creating an unintended press. An input lock cancels a touch press on content as it engages, so a locked panel captures and activates nothing.

The current touch constants belong to the [poke implementation](../../../lua/lunette-plugins/ui/host/private/poke.luau). They need headset tuning and are not copied defaults here. Their distances remain physical rather than scaling with a panel. A fingertip proxy supplies contact feedback, as [Motion and feedback](motion-and-feedback.md#fingertip-proxy) describes.

## Ray robustness

The laser passes every ray it produces, including a tracked hand's pinch ray, through the gain pipeline that [Manipulation](manipulation.md#gain-and-filtering) specifies, so filtering and the precision modifier apply to pointing as well as to grabs. The laser also locks a sufficiently steady ray while a trigger press begins, so a click does not slip onto a neighbour. Unlock thresholds prevent that lock from blocking a deliberate drag. The [laser provider](../../../lua/lunette-plugins/input/laser/README.md) owns the configuration and precise lock behavior.

A pull that begins on a drag control is exempt from the trigger lock: the surface answers `triggerDrags` at the press hit, and the laser leaves the ray live for the whole pull, so a slider or dial follows the hand. A control inside a scrolling ancestor does not inherit the ancestor's drag claim.

The mouse cursor does not pass through the laser's pipeline or its trigger lock, because pressing a mouse button does not move the cursor. The cursor applies its own pixel and angular gains, as [Manipulation](manipulation.md#cursor) describes, and the mouse precision modifier, which the cursor plugin owns, reduces them during every session that the mouse drives, as [Coarse manipulation](manipulation.md#coarse-manipulation) describes.

Trigger-induced movement is a measured source of selection errors. [Research](research.md#ray-pointing-research) records why the lock needs testing against moving as well as stationary presses. Sticky node margins and target selection through proximity hooks are not current host guarantees; [#70](https://github.com/philpax/lunette/issues/70) tracks that extension.

## Scrolling

Ray scroll input routes to the hit node and can bubble through its ancestors. Scroll over locked content is refused. Standard scroll controls also expose visible scrolling affordances and node-handle requests. Drag-to-scroll that competes with a descendant's drag axis needs the deferred gesture resolution in [#69](https://github.com/philpax/lunette/issues/69).

## Focus

Panel focus is separate from session focus. Focusing a text control by a press, traversal, or a focus request takes session focus. [UI host](../../../lua/lunette-contracts/panels-and-ui.md#ui-host) states when the control also shows the shared keyboard. Leaving that text focus ends its keyboard request. Pointer-focus controls can become the panel's focused node without redirecting typing away from a client window. A `none` control, such as a virtual keyboard key, does not take focus. Hover alone never takes focus.

### Focus traversal

The traversal bindings move focus when the focused node does not consume their input. The activate binding activates or engages a value control, and the dismiss binding dismisses. [Bindings](../../../lua/lunette-contracts/docs/manipulation.md#bindings) states when controller traversal applies, so that traversal never takes a controller's inputs from pointing or a session. The [bindings reference](../../users/bindings/ui-host.md) records the keys and controller inputs. An engaged value control uses directions to adjust its value and permits dismissal to return to navigation. The host exposes traversal requests for other bindings and switch access.

Panel transforms have non-pointer paths through the inspector's fields and the keyboard chords, as [Manipulation](manipulation.md#precise-tools) describes. A complete non-pointer path for reordering, drop targets, and other complex operations remains a session requirement. The existence of traversal does not establish that every proposed context-menu alternative is implemented. [#69](https://github.com/philpax/lunette/issues/69) owns the input work that affects those paths.

### Focus scopes and key routing

Keys reach the focused node before ancestor handlers. A text field can consume caret movement keys while another control leaves them to the traversal bindings. The current node and mount contracts do not provide the proposed general roving-group and panel-shortcut registration system. The [focus contract](../../../lua/lunette-contracts/focus.luau) owns held-key delivery and route loss.

Two consumers see keys before the focused node. A live manipulation session that holds key routing receives and consumes every key and text event while it runs, and otherwise the bindings broker consumes the chords that plugins bind. The [key routing order](../../../lua/lunette-contracts/docs/input.md#key-routing-order) states both, so a focused node must not assume it receives every key that the user types.

## Drag and drop

The session's drop service is separate from host node drags. A drag event does not create typed offers, a ghost portal, or cross-panel drop targets. Promoting a captured node drag into a drag-and-drop session remains part of [#69](https://github.com/philpax/lunette/issues/69). A manipulation session publishes hover and drop phases that a layout uses to place a target, as [Manipulation](manipulation.md#sessions) describes; those phases carry no typed data and are not a drag-and-drop session. Bridging a drop-service drag to Wayland also needs a compositor-originated data source.

## Disabled controls

Standard controls use a disabled reason to explain unavailable actions. The reason belongs in semantics and inspection as well as visible help. Prop validation and disabled rendering do not by themselves guarantee that every state change cancels an already-held gesture; kinds must preserve their input invariants when props change.

## The virtual keyboard

The virtual keyboard is a host panel, and its keys are host nodes with a focus policy of `none`, so a press leaves the focused destination in place. The panel is an input method: its presses leave the overlays of other panels open, and dialogs do not block it, because either can hold the field being typed into. A key types once, on press. Layouts do not follow the input hints of the focused field.

The [keyboard guide](../../../lua/lunette-plugins/input/keyboard/README.md) and [shared keyboard guarantees](../../../lua/lunette-contracts/panels-and-ui.md#keyboards) own that workflow. A complete text-entry path remains required without a physical keyboard.

## Open questions

- Gesture claim resolution between nodes, grab sphere tuning, drag-and-drop sessions, and non-pointer alternatives for reordering and drop targets in [#69](https://github.com/philpax/lunette/issues/69).
- Pick hooks and proximity assistance in [#70](https://github.com/philpax/lunette/issues/70).
- Touch input and drag-and-drop bridging to Wayland clients.
- Gaze selection and the hover behavior it requires.
- Near-touch and tracking behavior across runtimes and real headset hardware.
