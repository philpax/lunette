# Arc layout

Registers a named layout that places panels around a vertical circle facing its centre. It preserves caller order and uses panel widths for spacing. If the requested gaps exceed the span, gaps shrink uniformly and panels may overlap.

The arc is placed in the [workspace frame](../../session/workspace-frame/README.md): the configured centre is a position in the frame, and the arc faces along the frame's forward direction, so recentering carries an arranged arc with the frame. By default on Windows, each arrangement centres the arc on the current head position instead, still facing along the frame's forward direction. `anchor = 'origin'` uses the configured centre. The arc also uses that centre when head tracking is unavailable.

The [desktop consumer](../arrange/README.md) selects the layout name separately; changing the registered name does not change that selection.

The public [geometry extension](geometry.luau) computes angles and poses for custom layouts without registering this plugin or acquiring panels.

[Options](config.luau) · [Layout examples](../../../../examples/layout/)
