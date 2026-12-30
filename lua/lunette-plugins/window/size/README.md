# Window size

The `desktop/window-size` entry sets two sizes. `monitor` is the virtual monitor that applications see: an application chooses its first size within it, and a fullscreen or maximized window fills it. `largest` is the largest size that a window can be resized to, which a panel in space does not need a monitor for. A window can always be as large as the monitor. X11 windows never exceed the monitor, because it is the size of their screen.

A change applies to open windows at once. Disabling the entry leaves both sizes as they are until lunette starts again.

[Options](config.luau) · [Native outputs](../../../../docs/development/native/compositor.md#outputs)
