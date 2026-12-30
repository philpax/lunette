# Input

## Lua does the raycasting

Lua owns scene geometry and converts XR poses to pixel-space hits. Rust receives sink events, then resolves Wayland regions, subsurfaces, and popups. Window coordinates use logical surface units, which can differ from texture dimensions. [Compositor geometry](compositor.md#windows) owns that conversion boundary.

## Seats

Each Wayland seat has independent pointer, keyboard focus, and key state. Pointer motion does not take keyboard focus. The default seat lives with the compositor and cannot be destroyed. Other seats withdraw their globals and send leaves when destroyed. Multiple seats are native mechanism; Lua can choose to use one. Simulating several pointers over one seat cannot provide independent state.

Chromium, and so every Electron application, binds only the first seat that the compositor advertises, which is the default one. Input that another seat sends to a client that bound the default seat and not that one is delivered through the default seat, and the acting seat reports the cursor and the drag. The mouse and the keyboard use the default seat too, so on such a client only one of them acts at a time. A press or a scroll takes the seat unless a button of the other is down, the mouse takes it back by moving, and a controller's movement takes it only from a mouse at rest. Text and keys use the default seat's layout there. [The implementation](../../../crates/lunette-compositor/src/stand_in.rs) states the rules.

Each seat reports the cursor that the client under its pointer set: hidden, the compositor's own cursor, or a surface image with its hotspot. A seat returns to the compositor's cursor when its pointer enters another surface or leaves every surface, because a cursor belongs to the client that set it. Commits that offset the cursor surface move its hotspot, so the image moves while the pointer stays. A cursor surface without content, including a destroyed one, reports hidden, as a desktop shows nothing for it. The image's texture follows [texture lifetime](rendering.md#texture-import-and-lifetime), so Lua reads it each frame. Drawing the cursor is Lua policy.

### Seat lifetime

Source reload holds plugin-created seats while the replacement loads. A named seat can be reclaimed once, preserving its identifier and bound Wayland objects. Handover cancels its drag, releases keys and buttons on their original clients, clears modifiers and focus, and installs the replacement layout. Unclaimed seats are destroyed even if loading fails.

The hold avoids withdrawing and readvertising globals that clients have failed to follow. It belongs in native code because old plugin owners close before the new configuration exists. Instance reload and hard restart do not hold plugin seats. A toolkit grabs for a popup on a seat of its own choice, GTK on the first one, so the compositor closes a grabbed popup when any other seat presses outside every popup. Multi-seat drag behavior needs toolkit validation.

## Clipboard

One designated seat bridges the host clipboard and primary selection. Other seats remain isolated. Changing the bridge applies at a frame boundary without copying an existing selection retroactively. Bridging every seat would make copies race on one host selection.

Transfers preserve MIME lists and pass file descriptors between data owners; lunette buffers no content. Superseded host offers refuse reads, unoffered types are refused, and the bridge clears only selections it published. Echo suppression relies on cancellation preceding replacement announcement; the protocols do not guarantee that order, so reversed delivery can leave stale selections.

## Keyboard and keymaps

Native sinks accept key presses and releases, and explicit modifiers. A pressed key stays down on the seat's or the host's keyboard until its release, which a sink accepts even after its window has closed or its monitor has gone, because the keyboard outlives the target. A pointer button's release is accepted in the same way. A pressed modifier key changes the seat's modifiers as a physical one does. Explicit modifiers, which virtual sources use, do not synthesize representative key presses. Clients interpret events under the seat's XKB map and implement repeat from the session's repeat policy, which `lunette.setKeyRepeat` sets for every seat, including seats created later. Keymap queries are stateless and have no compose or dead-key state. A seat carries one layout group because there is no active-group switch operation. The binary reads inherited layout settings and supplies them explicitly to native libraries. `lunette.setKeymap` chooses names that replace those desktop defaults. Each seat resolves the names it was not given against the choice, so a seat created without a layout follows it, including seats created later, and a seat given its own layout keeps it. A seat whose keymap changes uploads it to every bound keyboard. A choice that does not compile is refused, and the compositor keeps the choice across a soft reload.

Host keyboard delivery uploads the seat layout before keys and refuses missing seats or failed uploads. [Host input](host-desktop.md#input-injection) differs for uinput, which uses the host layout.

Physical keys reach Lua from the desktop window and from [host input capture](host-desktop.md#input-capture). The frame dispatch tags each event with its source, as [the input protocol](../../../lua/lunette-contracts/docs/input.md#frame-dispatch) specifies, and the same routing serves both sources. The desktop window's text comes from the host's input method, which captured keys never reach, so the native layer produces captured text from the default seat's keymap with the modifiers capture holds. A command chord with Control, left Alt, or Super produces no text, Right Alt selects the third level, and control characters are not text, as with the window. Capture cannot read the host's lock state, so Caps Lock and Num Lock start off with each capture.

`sink:typeText` can temporarily upload a keymap for UTF-8 that the current map cannot express. It must not interleave with manual key events; clients process keymap changes asynchronously. Physical input routing sends keys rather than text to native sinks. [Shared input guarantees](../../../lua/lunette-contracts/README.md) own Lua delivery policy.

## Drag and drop

A release goes to the sink that received its press, even after hover moves. This preserves the client's implicit grab. The current hover determines the native drop target. [Compositor drag state](compositor.md#drag-and-drop) owns cancellation and icons. Host-to-lunette drag-and-drop is unsupported.

## Windows

The controller lasers retain separate Lunette seats for hovering and focus. A native click selects which seat can type into the foreground app. Windows draws its one cursor on the host desktop, and capture leaves it out, so a seat there always reports the compositor's own cursor. Windows supplies one physical pointer and keyboard, so whichever seat presses a mouse button first owns the drag until release. Captured mouse and keyboard input that reaches a native window goes through the same desktop injection and follows the same rules. While a window of an elevated application is in the foreground, Windows refuses that injection from a lunette process that is not elevated and withholds the physical input from its capture, as [host desktop](host-desktop.md#sources) describes. Native applications use the Windows clipboard through their ordinary shortcuts.

## XR backend

Input uses LÖVR's headset API. Gesture and movement policy stay in Lua; missing native capabilities belong in LÖVR rather than separate OpenXR action sets. The OpenVR backend initializes its manifest before sampling. An open dashboard suppresses buttons, axes, and scheduled haptics while retaining valid poses. Failed samples and recentering invalidate tracking; aim never substitutes for grip.

## Blocking input to the underlying application

OpenXR overlay input also reaches the application underneath. There is no standard blocking mechanism. A possible libmonado integration is runtime-specific and unimplemented. Clicking a panel can therefore also activate the underlying application. No Lua routing change closes this gap.

The gap concerns XR input. [Host input capture](host-desktop.md#input-capture) withholds the physical mouse and keyboard from the host desktop, so an underlying application that reads them through the host desktop receives none of the captured input. When capture ends, including through an automatic release, the underlying application receives the mouse and keyboard again.

## Known gaps

OpenVR bindings and haptic frequency mapping need hardware acceptance. Panel interaction with both Steam Frame controllers has been observed; this does not validate other bindings or wear detection. Multi-seat popup grabs, drag ownership, and handover remain less exercised in toolkits. Only source reload preserves plugin seats.

Live checks must cover the intended controller bindings, layout and arbitrary-text behavior, clipboard ordering, drag ownership, and seat transfer with GTK and Qt clients. Automated event and geometry recorders do not establish headset presentation. Shared Lua input limits belong in [the contracts](../../../lua/lunette-contracts/README.md).
