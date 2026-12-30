# Handles

The `desktop/handles` entry places handles on the frame attached around a panel, so the content's clip does not cut their hit areas. The frame's edges and corners resize the content: an edge changes one dimension, and a corner changes both. A separate scale handle, beyond the frame's bottom-right corner, scales the panel uniformly. On a curved panel, the edge handles follow the curved edges. The frame runs below a surface attached to the panel's bottom edge, such as a titlebar, so the bottom edge stays reachable. A target that cannot resize, such as a monitor mirror, shows the scale handle and no resize handles, and a panel under the transform lock shows no handles.

A resize keeps the panel's centre where it is, so the content grows on both sides and the dragged edge or corner follows the pointer at the panel's density. Centring the growth keeps the pose out of a resize, so a client that commits its size after the drag ends changes nothing but the size.

Dragging a handle starts a session, so handles take part in snapping, cancellation, and undo like every other mechanism. A resize of a window panel follows the size that the client commits, never the requested one, and a toolkit panel reflows its layout into the new size. [Scale and resize](../../../../docs/development/ui/manipulation.md#scale-and-resize) defines both operations.

A panel shows its frame, and the frame takes input, only while the user attends to the panel: while a pointer hovers the panel, a surface attached to it such as its titlebar, or the frame itself, while the panel holds keyboard focus or the keys are lunette's because the mouse cursor is on its titlebar or frame, while the panel is selected, and while a session moves or shapes it. Pointing at a panel reveals its frame, and the frame stays while the pointer is on it or crosses the gap from the panel to the scale handle, so every handle is reached from the content. An unattended panel draws no frame, and its frame takes no hit, so it neither costs drawing nor covers a neighbour. A shown frame also gives way to another surface's content that lies in its plane, such as a neighbour that snapping placed edge to edge, so a press there reaches that content rather than starting a resize. The frame keeps its geometry while its panel's shape stays the same, and its thickness follows the head's distance only once it has drifted by a tenth, so head motion does not rebuild it every frame.

The outline also shows where the keys go. The panel that holds keyboard focus has it in the `focusColor`, and while the keys are lunette's, the frame under the mouse cursor has it in the `activeColor` instead. A panel without resize edges or without a frame, such as a mirror, a dialog, or a panel under the transform lock, shows the outline only for this.

A frame directs its grab to its panel, so a chord that acts on the panel under the cursor acts on it over the frame too.

Controllers, hands, and the mouse cursor drag the handles through the same pointer path as any other control. A handle drag is a press of a visible control, so the plugin registers no bindings.

[Contract guarantees](../../../lunette-contracts/docs/manipulation.md) · [Workflow](../../../../docs/users/desktop-configuration.md#moving-and-shaping-panels)
