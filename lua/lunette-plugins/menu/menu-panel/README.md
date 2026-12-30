# Menu panel

The `desktop/menu-panel` entry shows the registered menu actions on a panel that stays where it is put. The mouse and the keyboard have no wrist to open the [wrist menu](../wrist-menu/README.md) on, so this panel gives them every action that the wrist menu offers. Both show the [action list](../README.md), which reads the [menu service](../action-registry/README.md), so a plugin registers an action once.

The panel is open at the first start, to the right of the [list of bindings](../../input/bindings-panel/README.md) and in its plane. The two know nothing of each other: their settings place them side by side. The Menu panel action, the panel's close button, and the menu binding close it, and the entry saves whether it is open. Placement memory returns it to where a grab leaves it.

The menu binding opens the panel with keyboard focus on its first enabled action, so the arrow keys and Return use it at once. A panel that is out of the user's view comes in front of the head and stays there, and one that is in view stays where it is. The binding closes the panel while the panel has keyboard focus, which returns the keys to the panel that had them.

The panel is essential, because it holds the action that brings hidden panels back. It is passive, so the mouse moving over it leaves keyboard focus where it is.

[Options](config.luau) · [Contract](../../../lunette-contracts/menu.luau) · [Bindings](../../../../docs/users/bindings/desktop/menu-panel.md) · [Workflow](../../../../docs/users/desktop-configuration.md#menu-and-keyboard)
