# Simulator

Drives the simulated head from the desktop window while no XR session runs, in place of LÖVR's built-in simulator. Dragging with the look button pulls the scene with the cursor: the point under the cursor when the drag starts stays under it, scaled by the look scale. The cursor stays visible, so a drag stops at the window's edge and continues with a second drag. The look drag starts only while the cursor points at no surface, so every panel, its titlebar, and the lunette modifier's mouse bindings keep the look button's input.

The movement keys move the head along its view and up and down, and the speed modifiers move it faster or slower. The movement keys apply only while no modifier is held other than the speed modifiers. The keys move the head while nothing has keyboard focus. While a window or text field has keyboard focus, the keys go to it, and the head moves only while the look button is held. The [bindings reference](../../../../docs/users/bindings/desktop/simulator.md) records the look button, the movement keys, and the speed modifiers.

The primary button belongs to the [mouse pointer](../mouse-pointer/README.md), which aims through the window's cursor in the simulator, so a click presses what is under the cursor. The desktop window remains a mouse and keyboard source in the simulator, so mouse and keyboard mechanisms run there without host input capture. The simulator can also capture host input, and there every release applies except those that depend on the XR session, as [Activation and release](../../../../docs/development/native/host-desktop.md#activation-and-release) states. Without capture, the host compositor receives keys before the desktop window, so it can intercept chords with the lunette modifier. The simulated hands are not driven. With the plugin disabled, LÖVR's simulator runs instead: it turns the head with a primary-button drag and points the left hand at the cursor, with the secondary button as its trigger.

The plugin does nothing while an XR session runs.

[Options](config.luau) · [Bindings](../../../../docs/users/bindings/desktop/simulator.md) · [Frame contract](../../../lunette-contracts/frame.luau)
