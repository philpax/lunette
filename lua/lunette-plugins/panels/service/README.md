# Panels

Creates window and monitor panels. The [desktop renderer](../renderer/README.md) draws them and offers pointer surfaces. Custom source renderers are responsible for their own window child surfaces.

Popups clip to the window panel and cannot receive pointer input outside it. Windows with visible child surfaces render in the scene instead of a composition layer. Granted layers remain rectangular and cannot be seen from behind; scene-rendered panels remain visible from behind.

A panel's curve and axis can change at runtime, and a curve may be signed. The scene path is general: a negative curve or a tilted axis draws a window or monitor in the scene, with the hit test, content, outline, and child meshes all mapped through the shared [curved-surface](../../graphics/curved-surface.luau) library. The composition layer is the exception, limited to an untilted positive curve where the headset reports `layerCurve`; a flat window claims and drives its layer whatever its axis, because the axis has no effect on a flat surface. A commit notifies while a preview does not. The layer, the hit test, and the scene mesh share one half-turn clamp, so an extent past the limit wraps once and stays consistent between them. Native mesh caches include the curve and the axis, so changing either rebuilds content, outline, and child meshes.

Each window and monitor panel is a manipulation target. Every panel pose that a plugin supplies to the service or reads from it is relative to the [workspace frame](../../session/workspace-frame/README.md), and the service converts it to runtime space for drawing and picking. [Scale and resize](../../../../docs/development/ui/manipulation.md#scale-and-resize) defines how a window panel follows the size its client commits and why a monitor mirror only scales. The transform lock and the input lock are independent, and the [lock guarantees](../../../lunette-contracts/panels-and-ui.md#locks) state what each refuses and what owner placement, rules, and restore still apply.

[Options](config.luau) · [Panel contract](../../../lunette-contracts/panels-and-ui.md) · [Shared rendering limits](../../../../docs/development/native/rendering.md)
