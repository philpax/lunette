# Panels and UI

Consumers and replacement providers preserve these resource, input, and appearance guarantees. The [contract declarations](.) own types; [input](docs/input.md) owns focus and pointer capture routing, and [manipulation](docs/manipulation.md) owns sessions.

## Panels

Follow `onAdded` and `onRemoved`, not private registries. Removal listeners run before owner authority ends; panels removed during unload are not announced from that owner's inverse. A hidden panel remains registered but is neither drawn nor picked and releases its layer. Window close requests client closure; monitor close dismisses capture and removes the panel. `hide` composes with the current `setHidden` override and with other owners’ hides. The creator can exclude a panel from workspace membership.

The panel registry and the UI host each draw one of their panels at another pose, scale, and opacity through `drawAt`, for an overview or a transition. The drawing leaves the panel's pose, visibility, and input as they are, and works while the panel is hidden. The caller supplies a live pass inside its own draw callback, sorts translucent panels, and draws each frame again. A window's titlebar belongs to the UI host, so a caller that wants it passes the window's surface to the host as well.

Curve changes at runtime notify on a commit and not on a preview. A native panel takes a signed curve and an axis, and the axis is normalised into `(-pi, pi]` at the record. A negative curve or a tilted axis draws in the scene; a cylinder composition layer holds only an untilted positive curve, and only where the headset reports `layerCurve`. A flat window claims and drives its layer whatever its axis, because the axis has no effect on a flat surface. The native service and the toolkit host map rays through the shared [curved-surface](../lunette-plugins/graphics/curved-surface.luau) library, so a native hit and a toolkit hit agree, and one half-turn clamp serves the layer, the hit test, and the scene mesh. Native content, outline, and child meshes split polygons across the axis so their vertices and normals follow the same cylinder.

One supplied dimension follows source aspect; supplying both fixes the rectangle. Drawing and picking share rounded and curved geometry, but granted layers stay rectangular at rounded corners. [Panels](../lunette-plugins/panels/service/README.md) describes the built-in renderer.

## Locks

Input locks belong to the panel registry, independent of decorations and visibility. A live owner changes a lock through `setLocked`; `onLockChanged` announces transitions. A locked panel retains drawing, picking, and manipulation but exposes no content sink. A toolkit input lock refuses content pointers, scrolls, touches, and focus, while a `lockFree` node such as the header band and a separately mounted overlay stay usable; content presses in flight are cancelled and no content activates. Decorations keep their own usable surfaces, including panels with native chrome. Lock eligibility compares sink delivery identities, not handle table keys. Multiple panels for the same source share sink eligibility: any locked panel denies that sink.

A transform lock is a surface property beside the input lock and is independent of it. The interaction service refuses every session on a transform-locked target, so no mechanism moves, rotates, scales, resizes, or bends it, and undo and redo do not change it. A transform lock that engages during a live session commits the session at its current state, so the target stays where the user stopped it and the commit enters the undo history. Owner `setPose` and `setSize`, rules, and restore still apply. [Sessions](docs/manipulation.md#sessions) owns the session guarantees. An input lock leaves sessions available, and a transform lock leaves content interactive.

## Joined frames

The optional [frame attachment](vocabulary.luau) validates the whole style before changing state and allows one live attachment per target. Disposal is idempotent; updates after disposal or target death raise. Ineligible targets keep a dormant attachment: native panels join only when visible, flat, and scene-rendered, and a flat panel's axis does not matter; UI panels join while visible.

An attached panel is placed on the target surface's bottom-edge frame from the surface's `curve` and `curveAxis`, so a bend or a tilted axis carries it. Targets draw the joined outline even without panel chrome. A curved target does not join its header, and the attachment's gap tells where the header stands, so the outline of a selected panel goes around it. Hiding, destroying, or unloading a titlebar releases its attachment. Retained titlebars synchronize after source and decoration updates but before picking. See the [panel renderer](../lunette-plugins/panels/service/README.md).

## Keyboards

A keyboard is a UI host panel that starts hidden. Its owner places and shows it, and the host offers and draws it. A hide key or the Close button asks the owner to hide the keyboard and hides nothing by itself. The service exposes no second programmatic key-delivery path. A key press types into the focused receiver and takes no focus. Hiding a keyboard, or a change of focus, releases its modifiers.

A panel created with `inputMethod` can type into anything that is open: a press on it leaves the overlays of other panels open, and dialogs do not block it. A press still dismisses the overlays that the panel itself opened.

## UI host

Panel coordinates are metres from the panel's top-left corner, with x right and y down; elevation is metres towards the viewer. Input, drawing, and inspection share these coordinates and the panel's curve. A node is hit only inside its bounds and inside every clipping ancestor. A raised node wins over a lower one, then the later sibling.

A portal's overlay is a panel of its own. It stays flat and tangent to a curved opener rather than curving concentrically, and a sticky portal keeps its opening pose while its content or the opener's bend changes, so a control inside it does not move under a dragging ray. Outside presses dismiss it as usual.

An owner-scoped hide withdraws drawing, picking, and focus without unmounting the panel. Several owners can hide the same panel; releasing one hide leaves the rest in force. Attachments, parented dialogs, and portals follow the visibility of their target. A hidden panel keeps its surface identity. Workspace exclusion does not exempt a panel from the hide-all action; the creator sets `essential` for that exemption.

A press captures the pressed node for that pointer. Release activates only the captured node and only inside it, and cancellation never activates. Relayout keeps a capture, a pointer cancel from the interaction service cancels it, and removing the captured node ends it without an event. When a kind registration changes, a replacement at the same path with the same kind carries focus, common declared state fields, hover, and capture, so an active drag releases on the remade node. Hover does not take focus. Focusing a text field through pointing, traversal, or a focus request takes session focus. The field also requests the shared keyboard, unless the user's latest press or key on a toolkit panel came from the mouse or the physical keyboard, because the physical keyboard is then at hand. A field that has the shared keyboard keeps it when the mouse presses the field again. Text fields edit single-line UTF-8 at extended grapheme boundaries; Luau owns editing and caret mapping, and native segmentation supplies the boundaries. A value set through props does not call `onChange`.

Outlet contributions render once for each placement, with separate state, in the outlet's order or by contributor name, and the host rejects a contribution built against an incompatible version or a second declaration of a name and version with another schema. An attributed outlet frames and clips each contribution and names the contributing plugin. Panels, kinds, visuals, contributions, and nodes end with their creation owners or the host. Errors from kind handlers, visuals, and component callbacks are reported through the protected-call boundary and do not stop the frame. Node ids are stable key paths within a panel, and `inspect` and `inspectNodes` report geometry and semantics without granting authority over another owner's panels. The [UI host](../lunette-plugins/ui/host/README.md) records rendering limits. Bidirectional text and input-method composition are unsupported.

## Themes

The [theme provider](../lunette-plugins/ui/theme/README.md) owns the session's one theme, below the UI host. A resolved theme is immutable, and a change of mode, accent, or accessibility option resolves a new one, which `onChanged` listeners then receive. Consumers that draw outside the toolkit compare the theme they applied with the current one. Default appearance changes only the theme that toolkit panels draw with. Appearance inherits through the session theme, provider options, and object overrides. Omission inherits, and zero is explicit. A colour change preserves a keyboard capture, while a geometry change cancels it after installation.
