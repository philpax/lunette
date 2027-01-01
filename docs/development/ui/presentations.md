# Presentations

A panel's presentation controls its placement policy. Application content remains a retained tree, so a caller can place the same component model in different panels without making each widget compute world poses.

## Pose policies

The host accepts the closed presentation values `world`, `follow`, `dialog`, and `attach`. The [host contract](../../../lua/lunette-contracts/ui-host.luau) owns their options. There is no public presentation registry, named pose-policy extension, or fallback from an unloaded presentation registration.

World panels stay at their supplied or initial pose until moved. Follow panels lazily follow the head. Dialog panels sit in front of their parent or the head and apply modality. Attached panels sit above a target surface and direct grabs to that target.

A caller can set a panel's pose explicitly, as the wrist-menu consumer does. Wrist and summoned placement are consumer policy rather than registered host presentations. A consumer can also fade a panel with an owner opacity, as the wrist menu does when it faces away from the head. The host animates that opacity with the theme's motion, multiplies it with its own fades, and withdraws the panel from pointer, touch, and focus input while it fades out or is nearly transparent. An overlay follows its opener's opacity. A plugin can hide every panel together with the host's `hidePanels` effect; an essential panel, such as the wrist menu, and its overlays and dialogs stay shown. There is no automatic angular-size preservation, presentation-scale system, or density transition protocol.

## Comfort

Panels need readable placement without continuous head locking. Following uses a threshold rather than tracking every small head movement. Touch-heavy content needs placement within reach and below sustained shoulder height. Those are constraints for consumers and headset tuning, not a guarantee that the host derives placement from a body profile.

## Density

Theme tokens determine the current control sizes. The host does not negotiate compact and comfortable density from a presentation's accepted interactors. A consumer that changes layout for a wrist or distant panel must pass that choice explicitly.

## Portals and overlays

The host's portal kind renders children into a separate overlay panel. It retains the logical relationship to the opener and can extend beyond the opener panel's bounds. It is not a general portal API for targeting any caller-owned panel or joining arbitrary focus orders.

### Positioning

An overlay anchors to its opener and supports the placement choices in the host contract, including width matching. Placement can flip when space requires it. This is not the full `xdg_positioner` model: the host does not derive a comfortable-field constraint region, body reach, or handedness-dependent placement.

A curved opener creates a flat overlay tangent to the curve at the overlay's centre, raised above its anchor. The overlay does not share a concentric cylindrical surface. Tooltips can opt out of hit testing so they do not block content behind them. A Settings popup opens above its gear: a flat overlay below would be occluded by a strongly bent panel, and a crossed axis can tilt the popup past horizontal. The popup is parented to the panel behind its titlebar: it keeps the local pose it opened at, so moving or turning the window carries it along while changing the bend does not move or turn the control being dragged, even though the titlebar itself follows the bent top edge. It returns to the opener's surface when dismissed and reopened.

A titlebar attached below a native panel sits on the target's bottom edge frame, tangent to the target's curve and axis, so bending or tilting the target carries it. The joined outline detaches when the target curves because the outline is a flat-panel feature. The titlebar's own curve and axis are a preview, not a properties commit. The titlebar's owner scales it with the target through `setScale`; the host keeps it as wide as the target, so a target that scales leaves its layout alone. Its top edge meets the target's bottom edge along the tangent; the titlebar's own curve makes that join approximate on a strongly curved target.

An input lock is content-only. The header band registers as `lockFree`, and a portal's overlay is a separate panel, so the Settings path stays reachable while the panel's content is locked. Any other content mount must be marked `lockFree` or it is locked with the content.

### Capture handoff

A portal can request handoff of a held ray press from its opener. The user can open a menu on press and release over an item to choose it. Releasing without choosing leaves the menu available for a separate click. A touch opener acts on release rather than transferring a fingertip already behind the overlay.

Handoff is an explicit portal behavior. It does not establish general node-to-node capture transfers or ancestor gesture arbitration, which remain deferred in [#69](https://github.com/philpax/lunette/issues/69). Creation and handoff occur at a scene-update commit, not a post-input commit in the same frame.

### Dismissal

Outside presses dismiss overlays, including presses reported outside toolkit surfaces. The opener belongs to the overlay chain so it can close an open menu without an immediate close-and-reopen cycle. Dismissal and owner cleanup also remove overlay content. Losing a press on which a handoff menu depends closes that menu.

### Focus

Overlay focus remains associated with its opener's panel rather than registering an independent session focus destination. Dialog panels are separate. The focus contract and host traversal implementation own key routing; suggestions and menus do not imply a general focus-scope registration API.

### Modality

A dialog is a panel with dialog presentation and optional parent. Panel modality blocks presses on its parent; session modality blocks other toolkit panels. A scrim marks blocked toolkit panels. Window panels and recovery controls remain outside this host-local blocking rule.

A dialog created on an owner survives removal of the particular opener node while that owner remains live. There is no `openDialog` element-mounting API: the caller creates and mounts the panel through the ordinary host and authoring contracts. The dialog's resource lifetime must not depend on a temporary menu item's component effect if it must survive that item's removal.

### Ids

Overlay node inspection follows the logical opener's keyed path. [Testing](testing.md#ids-and-inspection) records the addressing boundary.

## Notifications

The [notification contract](../../../lua/lunette-contracts/notifications.luau) owns posting, lifetime, actions, and history. Toast panels use follow placement and do not take focus. Actionable notifications also need a non-pointer path through their history or another accessible panel. A proposed notification behavior is not implied by the presentation name.

## World panels and arrangement

A grabbable world panel offers its name as its surface's placement key, and [placement memory](../../../lua/lunette-plugins/layout/placement-memory/README.md) saves its placement when it is dropped and restores it when a panel with that name opens. Placements saved in the host's older `placed` setting still apply until placement memory saves a newer one. Both stores hold poses relative to the workspace frame, as [Workspace frame](../../../lua/lunette-contracts/docs/manipulation.md#workspace-frame) states. A caller that poses a panel every frame disables grabbing rather than allowing that placement to overwrite its pose policy.

A grabbable toolkit panel is a manipulation target, and it scales and resizes as [Manipulation](manipulation.md#scale-and-resize) defines. Scaling changes its size in metres and keeps its layout size, so text and controls grow with the panel. Resizing changes its layout size at its current scale, and the host reflows the layout into the new size. Overlays scale with their opener, except that a Settings popup or another sticky overlay keeps the scale it opened at, so a scale slider inside it stays under the pointer that drags it.

This setting is not a maintained arrangement of toolkit panels. Tagging, automatic reflow, shared layout membership, and saved curvature are not guaranteed by it. [#71](https://github.com/philpax/lunette/issues/71) tracks maintained arrangements. Any persistent format change needs the old-reader, new-reader, and old-writer compatibility policy, including an appropriate format version rather than silently dropping unfamiliar fields.

## Input modes

There is no session input-mode service in the current contracts. Consumers manage their own placement and visibility from the input available to them. The wrist menu's summon path is consumer behavior, not an automatic host transition between registered wrist and summoned presentations.

The host does not provide an atomic presentation-and-density switch that waits for capture to end. A consumer that hides, moves, or recreates a panel during input must preserve its own focus and capture workflow.

## Adapting content

The React-like library has no `usePresentation` hook. A component that needs placement-specific content receives explicit props or reads a consumer-supplied context or store. Ordinary widgets need no knowledge of the panel's world pose.

## Relation to window panels

Window and monitor panels belong to the panels service. Toolkit chrome can attach above their target surface and follows its movement and size. Attachment does not promise inherited curvature.

A window submitted as a composition layer does not depth-compose with scene content. Toolkit chrome therefore stays outside the layer's rectangle when depth ordering over the client matters. Curved windows render in the scene rather than as the session's quad layers.

## Open questions

- Comfortable wrist placement and follow behavior across seated, standing, controller, and tracked-hand use.
- Transfer between caller-controlled wrist placement and a movable world panel without losing local state.
- Maintained toolkit-panel arrangements in [#71](https://github.com/philpax/lunette/issues/71).
