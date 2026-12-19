# Host capture

The `desktop/capture` entry presents host input capture in VR. It is a consumer of the native capture API and holds no capture state of its own. It adds the capture toggle to the wrist menu as an action, posts a notification on each transition and on each automatic release with the release's reason, and shows the capture state on the wrist gauntlet.

The native layer owns capture, its toggle binding, and its automatic releases, as [Host desktop](../../../../docs/development/native/host-desktop.md#input-capture) specifies. Disabling or replacing this plugin therefore leaves the native toggle and every automatic release in effect; it removes only the wrist menu action, the notifications, and the gauntlet indicator. [Capture](../../../../docs/development/ui/manipulation.md#capture) records the design.

[Menu contract](../../../lunette-contracts/menu.luau) · [Notifications contract](../../../lunette-contracts/notifications.luau) · [Bindings](../../../../docs/users/bindings/native/capture.md) · [Workflow](../../../../docs/users/desktop-configuration.md#capture)
