# Graphics

Graphics provides caller-owned drawing mechanisms without plugin leaves, an activation entry, or runtime services. Calls run in the caller's draw callback with a live supplied pass. The libraries acquire no pass, schedule no drawing, and select no provider.

- [Pass state](pass-state.luau), `@lunette-plugins/graphics/pass-state`, restores pass state and transform after a callback, including on failure, then raises the original failure.
- [Readout](readout.luau), `@lunette-plugins/graphics/readout`, draws a line of text on a backing in the theme's colours, over the scene, and gives the height that keeps its angular size constant.
- [Client pixels](client-pixels.luau), `@lunette-plugins/graphics/client-pixels`, creates opaque or alpha client-pixel shaders on first use. The supplied context releases them; selection returns no shader after the context or caller's live predicate ends. Drawing uses premultiplied alpha blending.
- [Curved surface](curved-surface.luau), `@lunette-plugins/graphics/curved-surface`, maps rays, panel coordinates, surface points, and frames on a flat or cylindrical surface, with the half-turn clamp both panel families share. `normalizeAxis` wraps an axis into `(-pi, pi]`, and `bendOf` and `panelOf` convert between panel coordinates and the bend frame, so a hit test and a mesh traverse the same cylinder. `bound` and `reaches` answer whether a ray passes near enough to a panel to meet it, so a hit test can skip its exact work for the rest. `anchored` gives the pose that keeps a panel's edge or corner in place at another size or curve. Rendering stays with each family: the native service builds CPU meshes and the toolkit host draws with its shader.
- [Rounded geometry](rounded-geometry.luau), `@lunette-plugins/graphics/rounded-geometry`, computes silhouettes, clipping, containment, and outlines from supplied values without acquiring graphics resources.
- [Rounded drawing](rounded-drawing.luau), `@lunette-plugins/graphics/rounded-drawing`, submits rounded faces and borders to the supplied pass. Each drawing owner registers its cache's `clear` with resource cleanup; eviction releases replaced meshes.

- [Panel outline](panel-outline.luau), `@lunette-plugins/graphics/panel-outline`, draws an accent ring with contrasting edges around a flat or curved contour. The caller supplies the panel pose, runtime-space centre, and the theme colours. The caller releases its cache when the outline is no longer drawn.

The [ownership contract](../../lunette-plugin/ownership.md) defines context cleanup. [Panel and UI guarantees](../../lunette-contracts/panels-and-ui.md) define clipping and presentation limits. [Shipped plugins](../README.md) defines public imports.
