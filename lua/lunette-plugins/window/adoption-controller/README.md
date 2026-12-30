# Window adoption

Places eligible application windows with configured default tags and filtering.

A later window of a running application, such as a file dialog, opens in front of the window that it came from, facing as that window does. The compositor does not report which window opened another, so the origin is the window of the same process and application id that has keyboard focus, or the newest one that shows. Every X11 window belongs to the X11 bridge's process, so the application id tells X11 applications apart. The pose wins over a saved arrangement, whose slots know only the order in which an application's windows opened, and gives way to the pose that the user gave the window. It also gives way while an application opens its saved windows again, and after a source reload, when each window has a [place of its own](../../layout/persistence/README.md#returning-windows). The size still comes from the saved slot. `atOrigin = false` leaves these windows to the arrangement and the layout, for a layout that tiles every window.

The pose-memory child records dropped window poses for later adoption. Its outage leaves adoption running but stops pose recording and restoration. Custom rule sources affecting initial placement must register before this entry.

[Options](config.luau) · [Adoption provider](../adoption/README.md) · [Placement precedence](../../../../docs/development/standard-plugins.md#placement)
