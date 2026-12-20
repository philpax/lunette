# Host desktop

`lunette-capture` owns host monitor enumeration, monitor capture, input injection, host input capture, and clipboard integration. `wlx-capture` is a pinned external dependency from the WayVR monorepo; fixes belong upstream rather than in a second implementation.

## Capture

Capture prefers the pinned version-3 `wlr-screencopy` path when its output matches the roster uniquely by logical geometry. Missing support, connection failure, or ambiguous matching selects xdg-desktop-portal. Portal selection requests monitors together and stores restore tokens. Direct streams need no portal grant. A configuration that never requests capture does not prompt.

The host output connection stays open and updates capture and pointer mapping together on hotplug or rearrangement. Logical geometry comes from xdg-output where available. Mode-and-scale fallback is inaccurate for fractional scale. X11 hosts have no monitor roster. The binary passes the host socket explicitly; a session started only through inherited `WAYLAND_SOCKET` has no enumeration or direct capture.

Portal streams match outputs by logical position, not enumeration order or backend-defined `mapping_id`. Direct frames report the output transform; portal frames report an undefined transform. Consumers apply the reported transform once and use logical geometry for proportions. [Rendering](rendering.md#texture-import-and-lifetime) specifies buffer lifetime.

Direct capture draws the host cursor into each frame, and portal capture asks for the embedded cursor, so a mirror's image carries the host cursor. The monitor API reports whether a mirror's image carries it, so the [mouse pointer](../../../lua/lunette-plugins/input/mouse-pointer/README.md) draws its own cursor where it does not. No capture source reports the host cursor's shape and position, as [Known gaps](#known-gaps) records.

### Identity and lifecycle

Monitor identity prefers make and model, then connector, then logical position. Wayland exposes no serial. Identical monitors can therefore fall back to connector or position, with a warning; identity is not guaranteed across every rearrangement.

Capture opens lazily once graphics import formats exist. Frames enter a bounded newest-frame queue. Portal pause retains the session; dismissal drops and joins the stream worker. Direct pause and drop inherit upstream's limitations. A device-lifetime guard prevents a detached exporter from using a retired Vulkan device.

Portal revocation stops affected streams and leaves them requested but pending. No silent re-request occurs until explicit selection, and the revoked token is discarded. Restoring automatically could resume capture the user just stopped. The cost is that backend closure for another reason also needs selection.

Revocation is inferred from PipeWire node removal because `wlx-capture` exposes no portal session closure. Only loss of every remaining node revokes the session; an unplug must not revoke other streams. The separate roster and node-watch connections can race, as recorded below.

Restore tokens are versioned state under the XDG state directory, not configuration. Each grant replaces the single-use token. Newer versions and unknown fields are rejected so an older writer cannot discard data it does not understand. The pinned response parser does not expose granted persistence mode, so it cannot be recorded.

## Input injection

`HidProvider` isolates host input. Opening tries uinput, then Wayland virtual input, then a dummy that injects nothing. Failures are reported. uinput works broadly but needs `/dev/uinput` access; membership of the input group also grants access to other input devices. Virtual input needs no device permission but depends on host protocols.

Virtual keyboards must receive a valid keymap before any key. The binary supplies the default seat layout; later host events upload their seat's layout first. Missing seats and failed uploads refuse keys. uinput uses the host's layout instead. Fatal connection loss replaces the provider with the dummy; nonfatal failures reach the caller and permit retry. Host injection does not use libei or the RemoteDesktop portal. libei is part of [input capture](#input-capture), where it carries the InputCapture portal's events to lunette.

### Relative injection

[Mirror passthrough](../ui/manipulation.md#mirror-passthrough) sends raw relative mouse motion to the host desktop instead of an absolute position. An application that locks the host pointer, such as a game, Blender during a continuous grab, or a nested virtual machine, reads relative motion, and absolute positions stop at the edge of the host desktop's layout. On Linux, `HidProvider` injects relative motion through a uinput device that reports relative axes or through a Wayland virtual pointer, which accepts relative motion. The uinput device for relative motion is separate from the absolute pointer device that [pointer mapping](#pointer-mapping) uses. Keys during mirror passthrough use the same keyboard injection as any other key.

On a Linux host where neither a relative uinput device nor a virtual pointer is available, the provider reports relative injection as unavailable, and the mouse pointer reports mirror passthrough as unavailable rather than starting it. The capture sources exclude the relative device like every other device that lunette creates, as [Device selection](#device-selection) states.

On Windows, `SendInput` injects relative motion as a mouse move without the absolute flag, so mirror passthrough is available there. Windows applies the user's pointer speed and acceleration to the move, as it does to a physical mouse, and an application that reads Raw Input receives the distance unchanged. User Interface Privilege Isolation limits relative injection as it limits other injected input: a window of an elevated application refuses it from a lunette process that is not elevated, as [Windows](#windows) states. The Windows capture source excludes the input that lunette injects, as [Captured input and the input domain leak](#captured-input-and-the-input-domain-leak) states.

## Pointer mapping

A panel hit maps through its monitor's logical rectangle and clamps to that monitor before reaching the provider. The transform is not applied again after rendering corrects the pixels. The provider receives the desktop bounding box, not monitor identities; per-monitor clamping prevents hits landing in layout gaps.

## The input domain leak

Compositor windows have independent pointer and keyboard state per seat. Mirrored monitors share the host desktop's cursor and keyboard focus. Two hands cannot create two host cursors, and typing reaches the host's focused application. Routing must distinguish window and host sink domains despite their common interface.

## Input capture

Host input capture takes the physical mouse and keyboard from the host desktop and delivers them to lunette. The capture seam in `lunette-capture` selects a source, grabs the devices, reports state, and releases them. [Manipulation](../ui/manipulation.md#capture) records why capture exists and how the cursor and key routing use it. Captured events reach Lua through the frame dispatch, tagged with their source; [the input protocol](../../../lua/lunette-contracts/docs/input.md#frame-dispatch) owns that tagging. The desktop window remains a separate source for the simulator.

### Sources

Capture tries evdev first, then the InputCapture portal. On Windows it uses Raw Input with low-level hooks. Capture opens its sources on a thread of its own when the session first presents a frame in the desktop window or an XR session, so the portal's permission dialog never holds the frame, and a session that presents nothing, such as the headless run that generates the bindings reference, opens no device and no portal session. Until the sources open, capture reports no source and refuses a start. On a host with no usable source, the capture API reports the reason for each source, such as missing device access or a portal backend without InputCapture, and the toggle reports that capture is unavailable.

The evdev source reads the event devices under `/dev/input` and grabs each one exclusively, so the host compositor receives nothing from a grabbed device. It needs read access to those devices, which membership of the input group grants; [Input injection](#input-injection) records what else that membership grants. The source works on any Wayland or X11 host because it bypasses the host compositor.

The portal source uses the xdg-desktop-portal InputCapture interface, which delivers captured events over libei. The portal delivers no input before activation, and the host compositor activates capture only when the host pointer crosses a barrier at a screen edge. The source places one barrier on the right edge of the rightmost screen, over that screen's full height, and moves it when the host's screens change. Opening the source may show a permission dialog, and the source waits at most 60 seconds for each portal answer, so startup cannot hang on an unanswered dialog. A release is done only once the compositor shows it, by stopping the EI devices or deactivating capture. A release call that fails, or input that still arrives more than half a second after a release step succeeded, means the compositor still captures: the source asks again, then disables and enables capture, and as the last resort closes the portal session, which leaves the portal source unable to capture until lunette restarts. Input that arrives during a release is discarded rather than kept for the next activation. The portal backends of GNOME, KDE Plasma, and Hyprland implement InputCapture. The COSMIC, labwc, and generic wlroots backends do not, so those hosts need the evdev source.

The Windows source registers for Raw Input, which supplies relative mouse motion and device identity, and installs low-level keyboard and mouse hooks, which withhold the input from the host desktop. The hooks run on a dedicated thread and hand their events to other threads, because Windows silently removes a low-level hook that does not answer within its timeout, which is at most one second since Windows 10 version 1709, and gives the application no notice. The source detects a removed hook by comparing the events that Raw Input and the low-level hook report over a short window. When Raw Input reports events within the window that the hook does not, the source treats the hook as removed, releases capture, and reports the release. The window absorbs differences in the order in which Raw Input and the hook deliver the same event, so an ordering difference is not hook loss. The comparison excludes input that User Interface Privilege Isolation withholds, whether from both or from only one of them, so withheld input is not hook loss either.

User Interface Privilege Isolation limits the Windows source. While a window of a process at a higher integrity level, such as an application run as administrator, is in the foreground, Windows does not deliver keyboard and mouse input to the low-level hooks or the Raw Input registration of a process at a lower integrity level. That input reaches the elevated window, and a lunette process that is not elevated cannot capture it. Microsoft documents User Interface Privilege Isolation for window messages and `SendInput`; developer reports, rather than Microsoft's documentation, establish its effect on low-level hooks and Raw Input.

After a removed hook releases capture, the Windows source installs the hook again, so the toggle keeps working. Raw Input keeps one registration per device class for the whole process, so only one Windows source opens per process. LÖVR's desktop window registers the mouse in relative mouse mode and removes the registration when it leaves that mode. The source registers again when its registration is removed and leaves one that another window holds, so captured motion and hook-loss detection stop while the desktop window is in relative mouse mode.

The Windows source reports keys in evdev numbering through the scan code table that Windows injection uses. A key outside that table, such as a media key, is withheld from the host while capture is active and does not reach lunette.

Remappers that inject their output, such as AutoHotkey and the Keyboard Manager of Microsoft PowerToys, pass through during capture. The hooks pass every injected event on, so that lunette's own injection reaches the host, and they cannot tell a remapper's injection from it: when a remapper's hook takes a physical key before lunette's hook and injects its replacement, the replacement reaches the host desktop rather than lunette. When lunette's hook sees the physical key first, capture takes it unremapped.

### Activation and release

The capture toggle is a native binding. It is a field of `conf.luau`, which the native layer reads at startup: once per Lua state, when the configuration first requires the native module, so neither a source reload nor a later change to LÖVR's resolved configuration moves the toggle. The native layer recognises it before Lua dispatch, so a running plugin can neither rebind nor consume it, and it is outside the key routing of manipulation sessions. The toggle starts capture with the evdev and Windows sources and ends capture with every source, which makes it the emergency release. With the portal source, only a barrier crossing starts capture: the toggle and the wrist menu action end portal capture but cannot start it. After the toggle ends portal capture, the source asks the host compositor to place the cursor at the centre of the screen that carries the barrier, so capture does not activate again at once. The [host capture plugin](../../../lua/lunette-plugins/input/host-capture/README.md) presents capture in the session through the capture API, including a toggle in the wrist menu and the capture state in VR. The native API reports the toggle to binding inspection as a reserved recovery binding under the pseudo-entry id `native/capture`, as [Bindings](../../../lua/lunette-contracts/docs/manipulation.md#bindings) states, so the [bindings reference](../../users/bindings/README.md) lists it.

The toggle is a tap of a single key. A tap counts only when that key is pressed and released with no other key press, button press, pointer motion, or wheel turn between, with nothing else held, and within the tap duration. The duration is measured between the times the kernel, the compositor, or the Windows hook gave the two events, so a backlog in the native layer cannot turn a long press into a tap. A user who holds the same key as a modifier during a drag, a chord, or a wheel zoom therefore never toggles capture.

While capture is active, the native layer withholds the toggle key's press until the press can no longer become a tap. A tap therefore reaches neither Lua nor, through mirror passthrough, the host desktop. A press that becomes part of a chord, or that outlasts the tap duration, reaches Lua before the event that shows it, so the order of the user's input is kept. A held toggle key reaches Lua only with its first event after the press; the portal source reports no key repeat, so there the next other input or the key's release delivers it.

The native layer refuses to start capture while the XR session is not visible, and it reports the refusal. While capture is active, the native layer inhibits the host's idle handling. The host sees no input from the captured devices, so it would otherwise treat the user as idle and lock or blank its screens, which would also darken the monitor mirrors. The inhibition runs on a thread of its own, because a host service can take many seconds to answer, so the toggle, the watchdog, and every release keep working while it waits.

The native layer also releases capture without a request from Lua:

- A watchdog releases capture when the Lua frame stalls, so a stalled Lua thread cannot hold the user's input.
- The sources release capture when the native capture worker stops responding. The worker beats a heartbeat whenever it takes a message or wakes for its watchdog, and the evdev source's reading thread, the portal source's thread, and the Windows hook procedure return the devices once the heartbeat is two seconds old, reporting the end with the reason `failed` for a worker that recovers. The portal source asks the compositor to let go, including while it waits for room in a full inbox, and the worker learns of the end once it responds. An activation that arrives while the worker is stale is released at once. A worker that dies ends capture through the frame thread's side, which delivers the releases of everything delivered as held and an end with the reason `failed`.
- Capture releases when the XR session stops being visible. Loss of XR focus alone, such as a runtime dashboard opening over the session, does not release capture.
- Capture releases when the host locks its screen, when a virtual terminal switch or logind makes the session inactive, and when the host sleeps, so the lock screen and the other session receive the input. On Linux, capture holds a logind sleep delay while it is active and lets go of it after the release, so the host suspends only once the devices are back. A screen saver's activation counts only from the process that owns the screen saver's bus name, so another session-bus client cannot pose as the locker.
- With the portal source, capture ends when the host compositor deactivates it.
- On Windows, a removed low-level hook releases capture, as [Sources](#sources) describes.
- Process exit releases capture with every source. The kernel drops evdev grabs when their descriptors close, including after a crash, and the portal session and the Windows hooks end with the process.
- On Windows, capture releases when the input desktop switches to the secure desktop. Ctrl+Alt+Del is the secure attention sequence, which no hook can block, and the secure desktop also hosts the lock screen and elevation prompts.

The desktop simulator can capture too. It has no XR session, so neither the visibility release nor the start refusal applies there, and every other release does.

A release during a manipulation session that the mouse or the keyboard drives cancels that session with the source reason, as [Interactor loss](../../../lua/lunette-contracts/docs/manipulation.md#interactor-loss) states.

Capture starts only once no key or button is held, so the host desktop never sees a press without its release. A source checks what its devices show held before it takes them, so a waiting start withholds nothing from the host, and checks again after, letting go if a press raced it. A start that still waits after ten seconds ends with the reason `held`, and its detail names each key and button that stayed held, so a key that a device reports stuck down does not leave the start waiting unseen. On release, lunette releases every key and button that it holds in its own sinks and in host injection, so neither a lunette client nor the host desktop keeps a stuck key. In Lua, the frame's key state stops reporting the keys that capture held, as [Frame dispatch](../../../lua/lunette-contracts/docs/input.md#frame-dispatch) states, and the [mouse pointer](../../../lua/lunette-plugins/input/mouse-pointer/README.md) cancels the presses of the buttons that capture held.

### Device selection

The evdev source captures only devices that report keyboard keys or relative pointer axes. It never captures power buttons, lid switches, tablets, or game controllers, so the host keeps handling power and lid events. Gamepads and tablets as XR controls are out of scope.

A grab takes a whole device, so a power, sleep, or wake key that a keyboard reports on the same interface as its typing keys is captured with that keyboard: while capture is active, it reaches lunette rather than the host's power handling. Power buttons on a device of their own, such as the ACPI power button or a keyboard's separate system-control interface, stay with the host.

Capture delivers keys and the mouse buttons from `BTN_LEFT` through `BTN_TASK`. A captured device's other button codes, such as the touch and tool reports of a mouse with a touch surface or the buttons an MMO mouse reports past `BTN_TASK`, are withheld from the host while capture is active and do not reach lunette. They never count as held, so a finger resting on a touch surface neither blocks a start nor the toggle.

The evdev source excludes the uinput devices that any lunette instance creates for [input injection](#input-injection), including the devices of another running instance. Captured input that reaches a host sink is injected again through those devices, and capturing them would feed the injected input back into capture. The devices report the virtual bus and vendor `0000`, which no physical device reports, with products `6c01` through `6c03`, so they borrow no identifier assigned to real hardware. The source recognises them by bus, vendor, product, name, and physical path together, which every instance sets alike.

A device that reports a switch is left to the host even when it also reports keys, so the host keeps its lid and tablet-mode events.

A device that another process already grabs, such as a physical keyboard that a key remapper reads, refuses a second grab. The source skips such a device and captures the virtual device that the remapper creates instead, so the user's remapping still applies. While capture is active, the source also grabs devices that appear later. A device that appears with a key or button held joins capture once its input shows nothing held, so the host never keeps a press whose release it does not see; a device that another process stops grabbing joins the same way. A device unplugged during capture releases the keys it held, and capture stays active with the remaining devices.

A remapper that grabs every keyboard, such as keyd with `[ids] *`, grabs lunette's injection devices too and types their input again on its own device, which capture takes, so injected input would loop back into capture. When capture starts, lunette tries to grab each of its own injection devices and lets go at once. If another process holds one, lunette logs a warning, and while capture is active host sinks refuse input and relative injection reports itself unavailable, as during portal capture. To keep host injection during capture, configure the remapper to leave lunette's devices alone; for keyd, the `[ids]` section excludes them with `-0000:6c01`, `-0000:6c02`, and `-0000:6c03`.

### Stopped process

A process stopped with SIGSTOP keeps its evdev grabs, and its watchdog does not run, so capture does not release. An exclusive grab withholds the device's events from every other input handler, including the kernel's SysRq handler, so SysRq does not recover the host either. Recovery requires killing the process from another machine, or plugging in a new keyboard, which the stopped process cannot grab.

### Captured input and the input domain leak

Capture does not close [the input domain leak](#the-input-domain-leak). Captured input that the routing sends to a monitor mirror goes through `HidProvider`, like input from any other source, so it shares the host desktop's single cursor and keyboard focus. The evdev and Windows sources exclude the input that lunette injects, so injected input reaches the host desktop and does not return to capture. The portal source cannot: EI delivers the host compositor's logical devices rather than the devices behind them, and while portal capture is active the host compositor sends every device's input to lunette, including lunette's own injection, so injected input would return to capture instead of reaching the host desktop. Host sinks therefore refuse input while portal capture is active, and relative injection reports itself unavailable then, so mirror passthrough does not start. Mirror passthrough sends captured motion and keys to the host desktop through [relative injection](#relative-injection), so it shares the same cursor and keyboard focus. Ending capture ends mirror passthrough.

## Clipboard

The host data-control client implements the compositor's selection seam. It belongs in capture because it serves host integration, not lunette's Wayland clients. [Input](input.md#clipboard) specifies the single bridge seat and descriptor-based transfers. Drag-and-drop across the host/compositor boundary has no protocol.

## Known gaps

The pinned direct backend cannot cancel or join a dropped worker, pause does nothing, and asynchronous failure does not reach lunette. A stream can remain marked mirrored without frames and cannot fail over to the portal at runtime.

PipeWire identifier reuse and delayed removal can stop a newly granted stream. Roster/node ordering can also mistake unplug for revocation; loss of the watch connection disables revocation detection for the run. Exposing the portal session's closure upstream would remove these limits.

No capture source reports the host cursor's shape and position, so the mouse pointer cannot draw the host cursor's shape in place of the cursor in a mirror's image. `wlx-capture` cannot request the portal's metadata cursor mode: it asks for the embedded cursor first, or for none. It does not negotiate the PipeWire cursor metadata that the metadata mode delivers, and its frames carry at most the cursor's position, without its image or hotspot. `wlr-screencopy` can only overlay the cursor. Lifting each limit needs a change to `wlx-capture` upstream. `wlx-capture` also does not report which cursor mode the portal granted, so a portal backend without the embedded mode leaves the cursor out while the mirror reports it embedded. The Windows backend turns cursor capture off and reads no cursor metadata, so a Windows mirror carries no host cursor; the mouse pointer draws its own over it, and mirror passthrough on Windows shows no cursor.

While the Lua frame is stalled, the watchdog returns the devices to the host at once, but the releases that host injection and lunette's clients need wait until the frame runs again, because the frame thread owns both.

There is no provider-order option. Hosts that bind absolute uinput to one display may have no usable whole-layout pointer, because host injection does not use libei. Host scroll conversion remains unmeasured, and dynamic output scale can flicker in clients such as GTK. Live checks must establish capture orientation, permission and revocation behavior, hotplug identity, host pointer mapping, keyboard layout, scrolling, and clipboard transfer on the intended host. Live checks must also establish input capture activation and release under each portal backend, remapper devices under the evdev source, injection into a mirror while capture is active, and relative injection during mirror passthrough, including pointer-locked applications. On Windows, live checks must establish hook-loss detection, the exclusion of input that User Interface Privilege Isolation withholds, the secure desktop release, and the session and suspend notifications that the source's message-only window receives.

## Windows

The Windows backend in `lunette-capture` lists top-level application windows and physical displays in desktop pixels. It opens Windows Graphics Capture for a selected window or display and leaves the system capture indicator enabled. A worker owns the capture session and D3D11 readback. Its one-entry mailbox carries the newest BGRA8 buffer to the frame thread. The backend recreates the frame pool on resize and reports when Windows closes the capture or the target disappears.

Windows shares one foreground window and one cursor. Input goes through the desktop and can be refused by Windows. `SendInput` injects only into applications at an equal or lower integrity level, so a window of an elevated application refuses input from a lunette process that is not elevated. The limit applies to absolute input and to the relative motion of mirror passthrough, which [Relative injection](#relative-injection) describes. Text entry requires the selected window to be foreground. A click requires the selected window to own the hit point. [Capture sources](#sources) describe the Windows input capture source and the same integrity limit on capture.

Run `cargo test -p lunette-capture --lib --features test-windows-capture` from an interactive Windows desktop to verify capture and resize with the test window.
