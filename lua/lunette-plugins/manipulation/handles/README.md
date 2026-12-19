# Handles

The `desktop/handles` entry places handles on the frame attached around a panel, so the content's clip does not cut their hit areas. The frame's edges and corners resize the content: an edge changes one dimension, and a corner changes both. A separate scale handle scales the panel uniformly. On a curved panel, the edge handles follow the curved edges. A target that cannot resize, such as a monitor mirror, shows the scale handle and no resize handles.

Dragging a handle starts a session, so handles take part in snapping, cancellation, and undo like every other mechanism. A resize of a window panel follows the size that the client commits, never the requested one, and a toolkit panel reflows its layout into the new size. [Scale and resize](../../../../docs/development/ui/manipulation.md#scale-and-resize) defines both operations.

Controllers, hands, and the mouse cursor drag the handles through the same pointer path as any other control. A handle drag is a press of a visible control, so the plugin registers no bindings.

[Contract guarantees](../../../lunette-contracts/docs/manipulation.md) · [Workflow](../../../../docs/users/desktop-configuration.md#moving-and-shaping-panels)
