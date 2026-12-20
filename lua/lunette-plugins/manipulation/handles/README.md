# Handles

The `desktop/handles` entry places handles on the frame attached around a panel, so the content's clip does not cut their hit areas. The frame's edges and corners resize the content: an edge changes one dimension, and a corner changes both. A separate scale handle, beyond the frame's bottom-right corner, scales the panel uniformly. On a curved panel, the edge handles follow the curved edges. The frame runs below a surface attached to the panel's bottom edge, such as a titlebar, so the bottom edge stays reachable. A target that cannot resize, such as a monitor mirror, shows the scale handle and no resize handles, and a panel under the transform lock shows no frame.

A resize keeps the panel's centre where it is, so the content grows on both sides and the dragged edge or corner follows the pointer at the panel's density. Centring the growth keeps the pose out of a resize, so a client that commits its size after the drag ends changes nothing but the size.

Dragging a handle starts a session, so handles take part in snapping, cancellation, and undo like every other mechanism. A resize of a window panel follows the size that the client commits, never the requested one, and a toolkit panel reflows its layout into the new size. [Scale and resize](../../../../docs/development/ui/manipulation.md#scale-and-resize) defines both operations.

Controllers, hands, and the mouse cursor drag the handles through the same pointer path as any other control. A handle drag is a press of a visible control, so the plugin registers no bindings.

[Contract guarantees](../../../lunette-contracts/docs/manipulation.md) · [Workflow](../../../../docs/users/desktop-configuration.md#moving-and-shaping-panels)
