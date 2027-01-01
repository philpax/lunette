# Manipulation

Manipulation holds the mechanisms that move and shape targets. Each plugin turns input into proposed states through manipulation sessions, which the [interaction service](../interaction/pointers/README.md) owns. A configuration disables or replaces one mechanism through a desktop patch without replacing the interaction service or the other mechanisms. [Manipulation](../../../docs/development/ui/manipulation.md) records the design, its terms, and its rationale. The [manipulation contract guarantees](../../lunette-contracts/docs/manipulation.md) define sessions, selection, the workspace frame, and binding registration, and the [history guarantees](../../lunette-contracts/docs/history.md) define undo.

- [Grab](grab/README.md), entry `desktop/grab`: direct grab policy for controller, hand, and mouse interactors.
- [Chords](chords/README.md), entry `desktop/chords`: keyboard modal sessions and nudges on single targets and groups.
- [Selection](selection/README.md), entry `selection`: the `lunette/selection` provider, which presents selected members as a single tool target.
- [Gizmo](gizmo/README.md), entry `desktop/gizmo`: translation, rotation, and scale handles on the tool target.
- [Inspector](inspector/README.md), entry `desktop/inspector`: the Transform section for the individual panel of a Settings popup.
- [Snapping](snapping/README.md), entry `desktop/snapping`: the alignment and increment assists. Groups support increment snapping.
- [Handles](handles/README.md), entry `desktop/handles`: resize handles on a panel's frame edges and corners, and the handle for scale and density.

The [workspace frame provider](../session/workspace-frame/README.md) is in the session category, because the frame is a reference for the whole session rather than a mechanism.

## Coupling

Mechanisms communicate only through the [interaction](../../lunette-contracts/interaction.luau), selection, and workspace frame contracts. A mechanism does not import another mechanism's entry, configuration, or implementation, and colocation in this category grants no private access. A mechanism that needs another mechanism's state reads it through one of those services or not at all. A mechanism adds actions to the panel context menu through the menu contract, so it does not import the titlebar's owner, as [Menu contributions](../../lunette-contracts/docs/manipulation.md#menu-contributions) states.

## Category libraries

The category libraries hold the geometry that more than one plugin uses. They activate no plugins and register no services. Importing one acquires no resources and caches no service; each call receives poses, frames, and tuning from its caller and returns values that the caller owns. The libraries can therefore move into the shared library root of [#76](https://github.com/philpax/lunette/issues/76) without change.

- `@lunette-plugins/manipulation/facing`: facing and constraint geometry. It computes the orientation that faces a head position in the workspace frame, with the roll of the frame or of the last orientation, the orientation offset relative to that facing, the projections onto an axis, a plane, or a rotation axis that mechanisms attach to a session as constraints, yaw, pitch, and roll in the workspace frame, moves within the subspace that a session leaves free, and where a ray falls on the line, plane, or turn that a drag follows as the ray's origin sees it, which the gizmo and the keyboard chords share.
- `@lunette-plugins/manipulation/density`: density as an operation. It reads the density of a target's state, and multiplies it into a proposal that keeps the width and the proportions within the content size limits, which the handles and the inspector share.
- `@lunette-plugins/manipulation/gain`: the gain stages. It provides adaptive filtering, speed-based gain with convergence, and the precision reduction as separate replaceable stages, and a velocity-scaling stage in the manner of PRISM as an alternative.
- `@lunette-plugins/manipulation/alignment`: alignment geometry. It finds the edge, centre, coplanarity, equal-spacing, level, and facing alignments between a proposed pose and nearby panels, pulls the pose towards them, and gives the guide geometry for each that holds.
- `@lunette-plugins/manipulation/gizmo-geometry`: gizmo geometry. It places handles at a constant angular size, tests them for hits, and maps a handle drag to a proposal constrained to that handle's degree of freedom.
- `@lunette-plugins/manipulation/cursor-projection`: cursor projection. It maps between a head-origin cursor ray and either a panel's pixel coordinates or a direction in the workspace frame.

The [laser provider](../input/laser/README.md) composes its gain pipeline from the gain stages, and the [mouse pointer](../input/mouse-pointer/README.md) uses cursor projection, so those libraries also serve the input category. [Shipped plugins](../README.md) defines public imports.
