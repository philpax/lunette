# Session actions

Adds Reload configuration and the optional Keyboard and Hide panels actions to the wrist menu. Hide panels hides every window and monitor panel, every toolkit panel except essential ones such as the wrist menu, and the keyboard, including panels that open while it is on, until it is chosen again. The hide panels binding, which the [bindings reference](../../../../docs/users/bindings/README.md) records, does the same as choosing it. It reads the left hand's upper face button through the [laser's](../../input/laser/README.md) face-button mapping, so it works only while a laser provider runs. A panel that another plugin hid stays hidden, and the keyboard returns where it was, if it was up. Hide panels stays on across a reload or restart. A keyboard-display or panel-registry outage does not disable reload.

[Options](config.luau) · [Menu and keyboard workflow](../../../../docs/users/desktop-configuration.md#menu-and-keyboard)
