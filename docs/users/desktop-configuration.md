# Desktop configuration

The shipped desktop runs from a Luau configuration. Its `main.luau` starts `@lunette-desktop`; settings change built-in entries, and patches add, replace, or disable plugins. Plugin authors can use the same configuration to [compose their own plugins](../plugins/writing-plugins.md).

## Copy and check a configuration

```sh
lunette --dump-config DIR
# Edit DIR/main.luau.
lunette check DIR
lunette --config-path DIR
```

`--dump-config` writes the runnable configuration and a `.luaurc` for the installed modules. A `.luaurc` copied from the repository resolves the wrong paths beside an installed configuration. `lunette check` checks types without running plugins; starting lunette validates settings and exercises behavior. With no custom configuration, lunette runs the shipped one directly.

The standard library is read-only: configuration code cannot patch `math`, `string`, `table`, or the other libraries, and assigning a global such as `type` or `pairs` raises an error. Plugins replace behaviour instead.

Lunette compiles Luau functions to native code once they become hot, which reduces the CPU time of frequently run configuration and plugin code. Compilation runs on a worker thread, and the compiled code takes effect between frames. `lunette --luau-execution interpreter` runs lunette interpreted instead, and a CPU or build without native compilation does so automatically and logs why.

## Settings

`desktop.run` accepts settings keyed by entry id. The [desktop composition](../../lua/lunette-desktop/init.luau) identifies those ids. Each plugin's configuration schema defines accepted values and defaults; its README describes use and controls. Unsupported or misspelt settings fail validation.

Settings keys and patch ids do not change with plugin directories. Configurations that import shipped modules directly use the [public import migration](../../lua/lunette-plugins/README.md); removed paths do not have compatibility aliases.

[`examples/desktop/main.luau`](../../examples/desktop/main.luau) combines settings, workspaces, and local plugins. To run an example, copy its `main.luau` and adjacent modules into the directory created above, keeping the generated `.luaurc` and configuration files.

## Change the composition

Patches target an existing entry by id or insert a local plugin's `definition`. A replacement can include its configuration. Settings and patches cannot target the same id. [`examples/keyboard/main.luau`](../../examples/keyboard/main.luau) replaces a provider; [configuration and composition](../../lua/lunette-plugin/configuration-and-composition.md) states patch ordering and validation rules.

## Menu and keyboard

The wrist menu exposes actions, including configuration reload, recenter and the lying-down toggle beside it, undo and redo, starting and ending capture, the [runtime manager](runtime-manager.md), accessibility, default appearance, and workspaces. These actions need no key chords. The most used come first, without a heading. [The menu by mouse and keyboard](#the-menu-by-mouse-and-keyboard) describes how to open the same menu without a wrist. Reload applies source edits without closing applications. [Recenter and lying down](#recenter-and-lying-down) describes recentering. The menu fades out as the wrist turns it away from the head, so it is not seen from behind or edge-on, and a faded menu takes no presses. Its `facing` option sets the angles. It goes about a second after its controller is switched off, and comes back with the controller.

Applications, at the top of the menu, lists the host's desktop applications by category in a submenu to the right, which opens on pointing at the row or pressing it. Choosing one closes the menu and puts the application's first window where the menu was. An application that needs an X server, such as VLC 3, opens only while [`xwayland-satellite`](https://github.com/Supreeeme/xwayland-satellite) runs, which lunette starts with the session when it is installed. A notification names an application that closes without opening a window. An application that expects a terminal runs in the first installed terminal emulator, or in the command of the `desktop/launcher` entry's `terminal` setting, as the [launcher](../../lua/lunette-plugins/menu/launcher/README.md) describes.

The hide panels binding hides every panel, and using it again shows them; the [bindings reference](bindings/desktop/actions.md) gives its input. It does nothing during a controller grab, where the same button holds the increment modifier and its double-tap cancels the grab. The wrist menu's Hide panels action does the same on every controller. The wrist menu stays available while panels are hidden.

Choosing a UI text field with a controller or a hand shows the shared keyboard. A field chosen with the mouse or the physical keyboard takes the physical keyboard's keys and leaves the shared keyboard away. Hiding the shared keyboard ends focus and keeps the text. The wrist menu's Keyboard action shows and hides it at any time. A key held down repeats. Shift, Ctrl, Alt, and Super apply to the next key when tapped, and to every key pressed while they are held, and Caps Lock stays on until it is pressed again. The `focus` entry's `repeatDelay` and `repeatRate` set how long a held key waits before it repeats and how often it repeats after, for the virtual keyboard and for applications' own keyboard input. The dropdown in the keyboard's header chooses between the 65% board, a full-size board, and a symbols and number pad, and the choice lasts across restarts. The `keyboard` entry's `keymaps` lists keyboard layouts to choose between, each with a name and the XKB `layout`, `variant`, and `options` it uses; with more than one, a second dropdown chooses between them. The chosen keymap applies to applications and to the physical keyboard as well as to the virtual keyboard's legends, and it lasts across restarts. A keymap with only a name is the desktop's own layout. On the 65% board, Fn switches to the function keys, grave, Insert, Home, End, Page Up, and Page Down, and a second press switches back. The keyboard moves, scales, and bends as other panels do, as [Moving and shaping panels](#moving-and-shaping-panels) describes. The [keyboard plugin](../../lua/lunette-plugins/input/keyboard/README.md) describes layouts and replacement.

A `keymaps` list with the desktop's layout first, then Swedish and Dvorak:

```luau
keyboard = {
  keymaps = {
    { name = 'Desktop' },
    { name = 'Swedish', layout = 'se' },
    { name = 'Dvorak', layout = 'us', variant = 'dvorak' },
  },
},
```

## Moving and shaping panels

Every panel can be moved, turned, brought nearer or sent farther, scaled, resized, and bent with motion controllers, with the mouse and keyboard, or with tracked hands. Each operation has a coarse form for large changes and a precise form for exact ones. The workflows below name each control by its role, such as the depth axis or the precision modifier, and the [bindings reference](bindings/README.md) gives the input for each role and input method. [Manipulation](../development/ui/manipulation.md) records the design and its reasons.

A manipulation lasts from the start of a grab, drag, or keyboard binding until it is committed or cancelled. The panel shows the result while the manipulation lasts. Committing keeps the result, and cancelling returns the panel to where it started. The workspace frame defines the workspace's up, forward, and origin; panels keep their positions relative to it, and [Recenter and lying down](#recenter-and-lying-down) describes how it moves.

### Grab and carry

The grab binding on a panel, or the titlebar grab binding on its titlebar, carries the panel with the controller, hand, or mouse cursor. The panel turns to face the head as it moves, and it keeps the tilt it had relative to that facing direction when the grab started, so a panel tilted back stays tilted back. Its roll stays level with the workspace frame. A panel carried over the head keeps the roll it has there, and turns back upright gradually as it comes down. Turning or tilting the head does not turn a held panel, so a seated, standing, or reclining user carries panels the same way. Releasing the grab commits it: the panel stays where it is, and its placement is saved.

Holding the rigid-follow modifier during a controller grab makes the panel follow the controller's full pose, as an object held in the hand does, which turns it freely. Releasing the modifier returns the panel to facing the head with the tilt it has at that moment.

During a grab, the depth axis moves the panel nearer or farther along the ray, faster the farther away the panel is, and the yaw axis turns it about the workspace frame's up. A controller's thumbstick drives one of the two at a time, whichever it is pushed towards first, until it returns to its centre, and a light push moves the panel slowly. A mouse grab has the depth axis too. Without a grab, the mouse depth binding moves the panel under the cursor nearer or farther, the grab scale binding scales it, and the grab rotate binding turns it: horizontal motion turns it about the workspace frame's up, and vertical motion tilts it forward or back. The `desktop/grab` entry's settings set the reach threshold, the yaw axis's speed, how far a rotate drag turns a panel, and how much one wheel notch scales it. A manipulation that the mouse drives follows the mouse alone, so moving the head neither moves nor turns the panel. During one, holding the mouse precision modifier slows the cursor. While a mouse manipulation lasts, every key goes to it, so a modifier held for it never reaches the focused window. A mouse manipulation started with the lunette modifier keeps its own bindings while that modifier stays held, so turning the wheel during a modifier drag moves the held panel nearer or farther.

A panel grabbed beyond arm's reach moves through smoothing and speed-based gain, so slow hand motion places it finely and fast motion moves it quickly. Pointing without a grab follows the controller directly. Holding the precision modifier slows the ray, a held panel, and the thumbstick's axes to a fixed fraction of full speed, for exact placement or for pressing a small control on a distant panel, and suspends alignment snapping. Once the modifier is released, the ray eases back to the controller. A panel grabbed within arm's reach follows the hand at full speed, and the precision modifier still slows it. Whether a panel is within reach is decided when the grab starts. The ray drawn is always the ray that picks.

With tracked hands, a pinch on a panel's content presses and drags, as a controller's trigger does. A pinch on a titlebar, or on a toolkit panel's header band, grabs the panel, and a pinch on an edge or corner of the panel's frame resizes it. A panel pinched within reach follows the hand directly, as a held object does. Hands have no precision, increment, or snap suspension modifier, so a hand places a panel exactly through the gizmo and the Transform section. A pinch drag scrolls toolkit content that scrolls by dragging; elsewhere, a hand scrolls through visible scroll controls. A pinch drag on a window or monitor mirror drags its content rather than scrolling it, because lunette passes no hand touch to applications, so a hand scrolls a window through the window's own scroll bars. A panel pinched beyond reach moves nearer or farther as the hand moves towards or away from the head, by a factor set when the grab starts, so a small hand movement moves a distant panel a long way. Two pinching hands on one panel scale it, and turn it about the workspace frame's up as the line between the hands turns.

A controller or hand that loses tracking for more than a moment during a grab commits the grab where the panel is. Releasing one of two controllers or hands continues the grab with the other. A mouse cannot join a controller's grab.

The menu control in a titled panel's header band, including a window or monitor titlebar, opens the panel's context menu with a controller, a hand, or the mouse, and the context menu binding also opens it with the mouse. Its Face action turns the panel to face the head and clears its tilt, its Adjust action selects the panel for the precise tools, and its Undo and Redo actions step through the history and name the change each would apply.

### Scale and resize

Scale changes a panel's size in metres and keeps its content size, so text and controls grow with it. Resize changes the content size and keeps the pixel density, so a window panel grows in metres as it gains pixels, and a terminal gains rows and columns at the same text size. Content size counts an application's logical pixels, so the output scale that lunette adjusts with a panel's distance changes how many pixels the application draws but not the panel's size in metres.

Two controllers or two hands grabbing the same panel scale it by the change in distance between them, and two hands also turn it. The gizmo, the inspector, and the grab scale binding scale a panel with one controller, one hand, or the mouse, and so does a drag of the dot beyond the bottom-right corner of the panel's frame. Scale is always uniform, so only a resize changes a panel's proportions.

A panel shows its frame while a pointer is over the panel, its titlebar, or the frame, while it has the keyboard, while it is selected, and while it is being moved, scaled, or resized; pointing at a panel and then moving onto its frame keeps the frame shown, and another panel's frame never covers a panel placed edge to edge with it. Dragging an edge of the panel's frame resizes one dimension, and dragging a corner resizes both. The panel grows or shrinks about its centre, so the dragged edge follows the pointer and the opposite edge moves as far the other way. An application resizes at its own pace and can settle on a size other than the one requested; the panel follows the size the application commits. A toolkit panel reflows its layout into the new size. A monitor mirror has a fixed content size, so it shows only the dot, which scales it.

### Settings popup and bend

A titled panel, including a window or monitor titlebar, shows a gear labelled Settings left of close. The Settings popup holds the panel's lock toggles, its bend and axis, and the Transform section that [Adjust precisely](#adjust-precisely) describes.

Each of the bend and axis is shown on a 0 to 180 dial that snaps to 22.5 degrees, with a centre button that flips the sign; the numeric entry accepts any value in range. The bend is the signed angle the surface turns from the centre line to its edge, so 0 is flat and 180 is a half turn to each side. The values apply while a control is held and are saved on release or a valid numeric entry; closing the popup reverts an uncommitted change, and a panel whose stored bend exceeds the drawn limit keeps that stored value until a commit. The popup is parented to the panel, so it moves and turns with the panel, but a bend does not turn or move the control under the hand. Window, monitor, and toolkit panels all take a signed bend and a full axis, so a panel can bend towards or away from the viewer and about any axis in its plane. Properties are saved in one store and restored for windows, monitor mirrors, and toolkit panels; the curve and the axis are saved independently, so a creator curve keeps a stored axis and the reverse. A window uses a composition layer only for an untilted positive curve and only where the headset supports curved layers; a negative or tilted curve draws in the scene. A change to the bend or axis is a manipulation, so it enters the undo history and the transform lock refuses it: while the transform lock is on, the bend and axis controls are disabled and say why. Recentering during a drag of a bend or axis dial cancels the drag and restores the bend.

### Adjust precisely

The Adjust action in a panel's context menu selects the panel for the precise tools, and with the mouse and keyboard the adjust binding over a panel does the same. One panel is selected at a time. Selecting a panel shows the gizmo and opens the panel's Settings popup at the Transform section. The Done action in the gizmo or in the Transform section, selecting another panel, the Adjust action or the adjust binding on the selected panel, and closing or hiding the panel each clear the selection. Selecting a panel does not take keyboard focus, so its content keeps receiving pointer and keyboard input while it is adjusted. The Escape key therefore reaches the panel's content and does not clear the selection. Grabbing needs no selection.

The selected panel shows the gizmo. Its three arrows move the panel along one axis each, its three plane handles move it within one plane each, its three rings turn it about one axis each, and its scale handle scales it. A handle changes only its own degree of freedom, so an unsteady hand moves the panel along one axis only. The gizmo's axes follow the panel by default. The Transform section holds a toggle that switches them to the workspace frame's axes, and a toggle that hides the gizmo and leaves the inspector available; the hidden state lasts across restarts. On a curved panel, the gizmo sits in front of the panel's centre, on the straight line between its edges, or just in front of the centre on a panel that bends away, and the frame's edge handles follow the curve. The gizmo takes pointer input where it overlaps the panel's content, and the content stays usable elsewhere. A controller, a pinching hand, or the mouse drags a handle, and so does a fingertip that touches it: the panel follows the fingertip along the handle until the fingertip moves off it. The Done handle beside the gizmo clears the selection. The `desktop/gizmo` entry's settings set the gizmo's size, as the angle an arrow covers in view, and whether a fingertip drags its handles.

The Transform section of a panel's Settings popup is the inspector. It edits that panel whenever the popup is open, whether or not the panel is selected. It shows the position in metres in the workspace frame; the orientation as yaw, pitch, and roll in degrees, where yaw turns the panel about the workspace frame's up, pitch then tilts it about its own horizontal axis, and roll then turns it about its own normal, so an upright panel has zero pitch and roll and pitch tilts a turned panel rather than rolling it; the width in metres and a scale factor relative to the width the panel had when the popup opened; and the content size and pixel density where the panel has content. Each value has a numeric entry, which the physical or the virtual keyboard types into. Each angle also has a dial that snaps to 5 degrees, and the scale factor has a slider from half to double. An entered pitch beyond 90 degrees is held at 90. A monitor mirror's content size is fixed, so its content entries are not editable, and the transform lock makes every field read-only. The bend and axis are edited through the popup's existing curvature controls beside the Transform section, which does not repeat them. A dial or slider previews at once, and releasing it or entering a valid value commits the change, which snapping does not alter and undo reverts; closing the popup reverts an uncommitted change. The section also holds Undo and Redo, each naming the change it would apply, the gizmo's toggles, and, while the panel is selected, Done. A panel lying flat has a pitch of 90 degrees, where yaw and roll turn about the same axis, so both fields change the same rotation.

From the keyboard, the transform move, transform rotate, and transform scale bindings start a keyboard manipulation of the selected panel, or of the panel under the cursor when nothing is selected. Mouse motion drives it. An axis key constrains it to that axis, first along the panel's own axes; pressing the same axis key again switches to the workspace frame's axes, and a third press removes the constraint. An axis key with the plane modifier constrains it to the plane that excludes that axis; a scale stays uniform, so neither constrains it. Typed digits set an exact value, which snapping does not change: a distance in metres for a move, an angle in degrees for a rotation, and a factor for a scale, with a period or a comma for decimals, a minus that switches the sign, and Backspace to erase. The digits follow the keyboard layout, and holding the minus switches the sign once. The commit and cancel bindings end it. A readout below the panel shows the operation, the constraint, and the typed value or the amount moved, turned, or scaled, so the manipulation's state is visible in the headset. While a keyboard manipulation lasts, every key goes to it, including keys it does not use, and no key reaches the focused window or another binding. A key already held when the manipulation starts is still released in the window that received it, and a key still held when the manipulation ends does not reach the window. The capture chord still works during a keyboard manipulation. With a selection, the nudge bindings move the selected panel by one increment within its plane or in depth, and snapping does not change a nudge. Holding a nudge binding repeats it at the keyboard's repeat rate, and a burst of nudges, held or pressed in quick succession, undoes in one step. The `desktop/chords` entry's `nudge` setting sets the increment, one centimetre by default.

### Snapping

Alignment snapping applies to every manipulation. It snaps a panel to the edges and centres of the panels near it, to a near panel's plane, to equal spacing with near panels, and to level and facing orientations in the workspace frame, and it draws a guide for each active snap. Panels farther away do not attract it. A curved panel shares another panel's plane when both bend about the same axis with the same radius. Snapping acts only along the directions that a manipulation leaves free, so it never pulls a gizmo drag off its axis, and it never changes a typed value, an inspector entry, or a nudge. During a mouse drag, holding the snap suspension modifier turns alignment snapping off until the modifier is released or the manipulation ends, and holding the precision modifier does so for the mouse and for controllers. A resize with the frame's edges and corners snaps the edge it moves to the edges and centres of other panels. Holding the increment modifier rounds movement, rotation, scale, and a resize's content size to fixed steps in place of alignment snapping. Controllers have no separate suspension modifier, so a controller places a panel without alignment by holding the precision modifier. A setting of the [snapping plugin](../../lua/lunette-plugins/manipulation/snapping/README.md) turns alignment snapping off, and the plugin sets the thresholds and steps.

### Undo and cancel

Undo reverts the last change in the desktop's history, and redo applies it again. The history holds every committed manipulation of a window, a monitor mirror, or a toolkit panel that lunette remembers by name, and a plugin that makes other undoable changes can add its own to the same history. The undo and redo bindings, the Undo and Redo actions in the wrist menu and in a panel's context menu, and the inspector each reach them, and each action names the change it would apply. Undo covers grabs as well as precise changes, so a panel moved by accident returns with undo. Repeated undo steps further back through the history, and a new change after an undo discards the changes that were undone. An undo or a redo moves the panel as a manipulation does, so its placement is saved. An undone resize asks the application for the earlier size and follows the size it commits, and the history records the size that the application settled on. Consecutive nudges, or consecutive wheel notches, on the same panel count as one manipulation, which ends once the `interaction` entry's `coalescingInterval` passes without another step, so the placement is saved once and one undo reverts them together. A key other than a modifier ends a burst of wheel notches at once and then works as usual, so the undo binding pressed right after a burst reverts it, and typing reaches the focused window. The history holds a bounded number of changes. It lasts while the runtime manager restarts a plugin, including the history plugin itself, and a configuration reload or a restart of lunette clears it. The [history plugin](../../lua/lunette-plugins/session/history/README.md) provides it.

Undo and redo are refused while a manipulation of the panel they would change is in progress, on a panel under the transform lock, and while the panel they would change is hidden. They are also refused for a moment after a resize, until the application settles on a size or a short deadline passes, because until then the resize is not in the history and an undo would revert an older change first. The `interaction` entry's `resizeDeadline` sets the deadline. Closing a panel removes its changes from the history, so a closed panel never stops undo. Undo and redo are also refused when something else, such as a layout, a rule, a restore, or the application, has changed the same property of the panel since the change, so undo never discards that change. A change whose plugin is not running, such as while the runtime manager restarts it or after the plugin is disabled, is refused until the plugin runs again. Undo never skips a change: a refused undo stops at that change, reports its reason, and continues from there once the reason no longer applies.

Escape cancels any manipulation that the mouse or the keyboard drives, such as a titlebar drag, and the cancel binding, two quick taps, cancels a controller's grab. A press held longer than about 0.2 seconds is a hold for increment snapping and does not count as a tap. Either returns the panel to where it started. A manipulation is also cancelled, and its panel returned, when the workspace frame moves or the headset runtime recenters outside lunette, when the panel closes or is hidden, when capture ends during a manipulation that the mouse or keyboard drives, when the plugin that started it stops, and when the plugin that runs manipulations is replaced. A cancellation returns only the properties that the manipulation changed, so a change that the application or a layout made meanwhile stays. A controller or hand that loses tracking for longer than the `interaction` entry's `trackingGrace` commits its manipulation instead, as [Grab and carry](#grab-and-carry) describes.

### Locks

While the input lock is active, a pointer-with-lock icon appears beside the Settings gear; while the transform lock is active, a move-gizmo-with-lock icon does. Each quick icon unlocks its lock. An unlocked panel shows neither, and the Settings popup holds both toggles. [Panels and UI](../../lua/lunette-contracts/panels-and-ui.md#locks) states the lock guarantees that plugins rely on.

The input lock affects panel content only. Locked content blocks pointing to panels behind it and receives no pointer, touch, scroll, or routed keyboard input, while the header band and the Settings popup stay usable, so the panel can always be unlocked. A content press in progress is cancelled and activates nothing. Locking releases held content input and focus; unlocking requires fresh input and restores no focus.

The transform lock stops every manipulation of the panel's position, orientation, distance, scale, content size, and bend: grabs, handles, the gizmo, keyboard manipulations, inspector edits, bend and axis edits, the Face action, and undo and redo are refused. A manipulation in progress when the lock engages is committed, so the panel stays where the lock caught it. Owner placement, rules, and restore still position the panel. The locks are independent, so an input lock leaves grabbing available and a transform lock leaves content interactive.

### Recenter and lying down

The recenter action in the wrist menu moves the workspace frame to the head. It takes the head's position and the horizontal direction the head faces, keeps the floor height, and keeps the frame's up vertical. Panels move with the frame, so the arrangement returns to the same place around the user. Where the headset runtime supports recentering, the same action also recenters the runtime, so a game or another application running beneath lunette follows it and stays consistent with the panels. The `workspace-frame` entry's runtime recenter setting, which is on by default, controls this; with it off, or on a runtime that cannot recenter, the action moves only lunette's workspace. A recenter made outside lunette, such as from the headset runtime's own menu, moves lunette's panels with the runtime. Either kind of recenter cancels a manipulation in progress and returns its panel. The action is unavailable while head tracking is unavailable. The workspace frame lasts across restarts, so a restart restores the frame and the panels around it.

The wrist menu's lying-down toggle, beside recenter, turns the workspace frame's lying-down setting on or off, and the change takes effect at the next recenter. The setting lasts across restarts. With the setting on, recentering first counts down for three seconds in front of the user, which leaves time to look away from the wrist menu, and then takes the head's full orientation: forward points along the view, and up points towards the crown of the head. A reclining user then places the whole workspace overhead with one recenter, and grabbing, snapping, and the inspector's coordinates follow the reclined frame. The headset runtime itself stays level, so a game beneath lunette is not tilted.

lunette does not detect lying down. Without the lying-down setting, the workspace's up stays vertical, so a user lying on their back who places panels on the ceiling finds that a panel near straight overhead keeps whatever roll it had, and a panel farther from overhead takes its roll from the vertical rather than from the user's head, so ceiling panels do not stay upright relative to the user. A user who lies down turns the lying-down setting on and recenters. The [workspace frame plugin](../../lua/lunette-plugins/session/workspace-frame/README.md) describes the settings, and [LÖVR integration](../development/native/lovr-integration.md#runtime-playspace-reset) describes the runtime recenter.

## Mouse and keyboard

The physical mouse and keyboard reach lunette in two ways. The lunette desktop window receives them while it has input focus on the host desktop, as the desktop simulator uses them. Host input capture takes them from the host desktop altogether, so they work while the headset is worn and the desktop window is out of sight. [Host desktop](../development/native/host-desktop.md#input-capture) describes the capture sources and their release guarantees.

### Capture

Capture is off until it is asked for. The capture chord, Super+Shift+Escape by default, starts and ends it, and so do the Capture button on the [list of bindings](#list-of-bindings) and the capture action in the wrist menu. For the chord to start capture, lunette reads the host's keyboard while capture is off. It uses that only to see the chord, and no plugin receives those keys. `t.lunette.capture.listen = false` in `conf.luau` turns this off, and lunette then opens no input device until capture starts. The chord does not start capture through the desktop portal either, because the portal gives lunette no keys beforehand.

`lunctl 'lunette.startInputCapture()'` starts capture from the host desktop. Where the chord does not start it, a key binding of the host compositor that runs this command does. For niri:

```kdl
Mod+Shift+Escape { spawn "lunctl" "lunette.startInputCapture()"; }
```

The capture chord always ends capture, as soon as the last of its keys goes down, whatever else is held or moving. With the binding above, the same keys start and end capture on every host. The [bindings reference](bindings/native/capture.md) lists the chord. Capture starts once no key or button is held, and a start that waits for a held key says so after a second and gives up after ten, naming the key that stayed held. The capture button on the wrist gauntlet shows whether capture is active, and a notification appears each time capture starts, ends, or refuses to start, with the reason. The [host capture plugin](../../lua/lunette-plugins/input/host-capture/README.md) presents these. While capture is active, the host desktop receives none of the captured input. Ending capture releases every key and button that lunette holds, in applications and on the host.

The configuration's `conf.luau` sets the chord, lunette reads it at startup, and no plugin can rebind it, so the chord ends capture even when a plugin misbehaves. `t.lunette.capture.chord` lists the keys that are held together, as LÖVR key names such as `{ 'lgui', 'lshift', 'escape' }`, in which a modifier stands for either side of the keyboard. A configuration without the `listen` field leaves it off.

Capture also ends without the chord when lunette stops responding, when the headset runtime stops showing lunette, when the host locks its screen, switches to another virtual terminal or user session, or sleeps, and when lunette exits or crashes. It does not start while the headset runtime is not showing lunette, while the host is locked, or while another session is in front. A runtime dashboard that opens over lunette takes focus without hiding it, so capture continues. Capture ending during a mouse or keyboard manipulation cancels the manipulation. While capture is active, the host desktop does not lock or blank its screens for inactivity, because it receives no input. The desktop simulator can capture too, and there every one of these applies except those that depend on the headset runtime.

On Linux, lunette learns of a lock from logind and from the screen saver services of GNOME and KDE. Some compositors, such as niri, tell logind about every lock, whichever locker runs. On one that does not, a locker that is started directly, such as swaylock run from a swayidle timeout, is invisible to lunette, and capture keeps the keyboard that the lock screen needs. While the screen is locked, `loginctl show-session "$XDG_SESSION_ID" -p LockedHint` prints `LockedHint=yes` where the compositor reports the lock. Where it prints `no`, locking through logind avoids the problem: `loginctl lock-session` in place of the locker, with the locker in swayidle's `lock` hook.

```sh
swayidle -w timeout 600 'loginctl lock-session' lock 'swaylock -f'
```

On Linux, capture reads input devices directly when the user has access to them. Where it has none, the refusal gives the steps: run `sudo usermod -aG input $USER`, then log out and in. Every program the user runs can then read every keyboard and mouse. Capture leaves alone a device that another program already holds, such as a key remapper's physical keyboard, and captures the remapper's virtual device instead. A remapper that takes every keyboard also takes lunette's own virtual devices, so while capture is active monitor mirrors take no mouse or keyboard input; excluding lunette's devices from the remapper, which [Host desktop](../development/native/host-desktop.md#device-selection) describes for keyd, keeps them working. Capture takes keyboards and mice only, and leaves power buttons, lid switches, tablets, and game controllers to the host.

Without device access, capture uses the desktop portal's input capture, which GNOME, KDE, and Hyprland provide. There a start may ask for permission, and then a notification says that moving the host pointer past the right edge of the rightmost screen starts capture. The edge is armed only from the start until capture ends. The chord and the wrist menu end portal capture. While the start still waits at the edge, lunette receives no keys, so the chord does nothing there, and the wrist menu or `lunctl 'lunette.stopInputCapture()'` disarms the edge. Portal capture also ends when the host desktop deactivates it. When it ends, lunette asks the host desktop to place the pointer at the centre of that screen. While portal capture is active, the host desktop sends lunette's own input back to lunette, so monitor mirrors take no mouse or keyboard input and relative mouse mode is unavailable until capture ends. COSMIC, labwc, and other wlroots desktops provide no such portal, so they need device access. On a host where neither works, the refusal says why for each.

A lunette process stopped with SIGSTOP, such as one paused in a debugger, keeps the devices it captured, and the kernel's SysRq keys do not work on them either. Killing the process from another machine releases them. A keyboard plugged in afterwards also works on the host, because the stopped process cannot capture it.

On Windows, Ctrl+Alt+Del cannot be captured, and capture ends when Windows switches to the secure desktop, which shows the Ctrl+Alt+Del options, the lock screen, and elevation prompts. While an application that runs as administrator has the foreground, Windows does not deliver input to a lunette that runs without administrator rights, so that input reaches the application uncaptured. When Windows removes lunette's input hook, capture ends and lunette reports it.

### Keys and chords

What lies under the mouse cursor decides where the keyboard goes, without a click.

| Under the cursor | Where the keys go |
| --- | --- |
| A window | To the window. Super with a bound key is lunette's. |
| A monitor mirror's picture | To the host desktop, Super included, so its window manager works as usual. |
| A lunette panel, such as the menu | To that panel. |
| A titlebar, frame, or handle of any panel | To lunette. Super with a bound key acts on that panel, also on a mirror. Every other key goes nowhere. |
| Empty space, a notification, the virtual keyboard, the wrist gauntlet, or an input-locked panel | Where they went last, unless that was a mirror's picture. The keys are then lunette's, and typing goes nowhere until the cursor reaches a panel again. |

- Only the mouse moves the keys. A panel that opens, closes, or moves under a still cursor does not take them, and neither does pointing with a controller or a hand. Pressing a panel with a controller does.
- While a key or a mouse button is held, the keys stay. They move at the release.
- The menu opens with the keys and keeps them until the mouse moves onto another panel. When it closes, the keys return to the panel that had them.
- A half-typed text field waits while the mouse is elsewhere.
- A click on empty space takes the keys from every panel until the mouse moves onto one.

Volume, playback, brightness, and launcher keys always act on the host desktop.

The panel that has the keys shows an outline. While they are lunette's, the frame under the cursor lights instead, and a key that goes nowhere shows the line `Keys go to lunette here`.

These keys follow Super, or the leader:

| Key | Action |
| --- | --- |
| G, R, S | Move, rotate, or scale the panel with the keyboard and mouse |
| A | Adjust the panel under the cursor precisely |
| Z, Shift+Z | Undo and redo |
| Arrow keys | Nudge the selected panel within its plane |
| Page Up, Page Down | Nudge the selected panel in depth |
| Home | Bring the cursor to where the head faces |
| F | Show where the cursor is: rings close in on it, and a trail leads to it while it is out of view |
| M | Open the [menu](#the-menu-by-mouse-and-keyboard) in front of the user, where the arrow keys and Return work at once, or close it |
| P | Start relative mouse mode over the monitor mirror under the cursor |
| / | Show or hide the [list of bindings](#list-of-bindings) |

The leader, Super+Space, is lunette's everywhere, also over a mirror's picture. The next key or mouse gesture then counts as if Super were held, so the leader then R rotates the mirror. The line `Super+...` shows at the cursor while lunette waits, and a trail leads to a cursor that is out of view, also over a mirror. Escape or an unbound key ends the wait, a nudge extends it by a second, and holding the leader keeps it open. The leader pressed twice sends Super+Space itself.

While the mouse drags a panel, holding E turns the panel where it is: the mouse then rotates it instead of moving it. Shift with E rounds its angles to multiples of 45 degrees. F turns the dragged panel to face the user. The `desktop/grab` entry's `turnGain` and `turnStep` settings set how far the mouse turns a panel and the step.

During a manipulation, every key goes to the manipulation, and Escape cancels it. A chord or gesture that cannot act, such as one on a panel under the transform lock, says why in a notification, and no application receives any part of it.

With the `desktop/keyboard-focus` entry's `rule` setting at `click` in place of `follow`, only a click moves the keys. Titlebars, frames, and handles stay lunette's. The `bindings` entry's settings choose the leader and the modifier, and the [bindings reference](bindings/README.md) lists every default. In the desktop simulator without capture, the host desktop receives keys first and can take chords with Super for itself.

### List of bindings

A panel low in front of the user lists what the mouse and keyboard do, each action once with every input that does it. An action and its input light up while they are in use. During a manipulation that the mouse or the keyboard drives, it lists the keys and gestures that act on that manipulation. A line below the list says whether the mouse and keyboard are captured and what the keys go to.

The panel is open at the first start. Super+/, the Mouse and keyboard action in the wrist menu, and the panel's close button open and close it. A closed panel stays closed at the next start, and a moved one returns to where it was left. The `desktop/bindings` entry's `distance` and `drop` settings set where it first opens.

### The menu by mouse and keyboard

A right click on empty space opens the wrist menu's list at the cursor, facing the user. It has the same physical size at every distance. Super+M opens it in front of the user with the keys, and closes it while it has them. When the menu is already open and in view, Super+M gives it the keys where it is. A click on empty space closes it, and another right click moves it. Grabbing it makes it stay until its close button is pressed or lunette reloads or restarts. A menu pulled off the wrist is there again after a reload or restart. The `desktop/menu` entry's `away` setting sets the scale and the content size that it opens with, and `expanded` the content size on the wrist.

### Mouse gestures

The mouse follows the same table. Over a window or a lunette panel, Super with a drag or the wheel moves, rotates, and scales the panel, and everything else goes to the content. Over a mirror's picture, everything goes to the host desktop with the modifiers that are held, unless it follows the leader. On a titlebar, frame, or handle, every gesture is lunette's.

### Cursor

The mouse drives a cursor that stays fixed in the world, so turning the head does not move it. The cursor is a ray from the head, and it lands on whichever panel lies in its direction, at any distance. The same movement of the mouse turns the cursor equally far on a panel and in empty space, whatever the panel's distance and angle and however fast the movement. The `desktop/mouse-pointer` entry's `speed` setting sets how far. On a panel, the cursor moves with the panel when the user leans or something else moves the panel. Off panels, it stays at the depth of the panel it last left, and the wheel moves it nearer or farther, until it lands on a panel again. Over a panel, the wheel scrolls, and Super with the wheel moves the panel. While a plugin carries a drag payload on the cursor, such as an application that a launcher drags, the cursor depth binding moves the cursor and the payload nearer or farther. A grabbed panel's depth follows the grab's depth axis instead. The cursor recenter binding returns the cursor to the direction the head faces. In a headset session, the cursor hides after the mouse pointer's `idleTimeout` passes without mouse input, so it does not hover whatever lies under it. The keyboard keeps typing where it was, and the next click, wheel movement, or chord acts on the panel under the hidden cursor at once. A held mouse button, a carried payload, and a manipulation that the mouse drives keep the cursor. Each frame, the cursor lands on the first surface along its ray, so a popup or panel that moves in front of the cursor's panel receives hover and clicks. Lunette draws one cursor; a host cursor shown in a monitor mirror's image is part of that image. Over an application's window, the cursor takes the image the application asks for, such as a text cursor over a text field, and the mouse pointer's options can choose the lunette cursor instead. In the desktop simulator, the cursor follows the desktop window's own cursor, and after a mouse manipulation it closes in on the window's cursor as the mouse moves rather than jumping to it.

The [mouse pointer](../../lua/lunette-plugins/input/mouse-pointer/README.md) describes how the cursor looks over window panels, monitor mirrors, and toolkit panels, and its [options](../../lua/lunette-plugins/input/mouse-pointer/config.luau) choose that appearance and set the cursor's size, colour, and outline. [Moving and shaping panels](#moving-and-shaping-panels) describes the mouse bindings that move and shape panels.

### Controllers beside the mouse

Controllers and hands work while the mouse and keyboard do, each with a pointer of its own. Pointing with a controller does not move the keys, and pressing a panel with it does, until the mouse moves again.

A controller can stay switched on while it lies on a table. After about three seconds without movement or a touched control, its ray switches off, so it points at nothing and leaves a monitor mirror's cursor to the mouse. Picking it up, or using its trigger, grip, thumbstick, or face buttons, brings the ray back. The `laser` entry's `rest` settings set how long that takes and how much movement counts, and `rest = { enabled = false }` keeps the ray on.

### Relative mouse mode

Some applications lock the host pointer and read its motion, such as games, Blender during a continuous grab, and virtual machines. They do not work with the cursor's positions on a monitor mirror. In relative mouse mode, the mouse sends its motion to the host desktop as it is. With the cursor over the mirror, the leader then P starts the mode: lunette hides its cursor and gives the mirror the keyboard, and the motion, the buttons, the wheel, and every key go to the host desktop. The host's own cursor in the mirror shows where input goes. The leader ends the mode, and lunette's cursor shows again where it was. That press does nothing else, so the next click or key goes where it would without the leader. A lunette chord after the mode takes another press of the leader. Controllers and hands keep working throughout, but pointing at a mirror with one does not move the host's cursor until it presses.

Relative mouse mode works only while capture is active, and it ends with capture. It also ends when the mirror is locked, hidden, or closed, or when another panel takes the keyboard. Where it cannot start, a notification says why. On Windows, a window of an application run as administrator refuses the input of a lunette process that is not run as administrator, as it refuses other input from lunette.

## Windows, monitors, and workspaces

On Windows, the wrist menu's Windows group lists visible application windows. Refresh window list updates the entries. Selecting a window opens its panel and leaves the other panels available. The default arc arranges unplaced windows around the current view whenever the layout changes. Dragging a window keeps it at the position where it was dropped. Select Stop sharing next to a captured window to remove its panel and keep the application open. A panel follows changes to the application window's size and closes when the application closes. The panel titlebar's close button asks Windows to close the application window.

Windows panel content accepts clicks and drags on exposed parts of the window. Clicking a window gives it focus for typing, shortcuts, and scrolling. Windows foreground focus can change outside VR. A covered point refuses pointer input, and text and shortcuts require the target window to hold foreground focus.

The Monitors group lists attached Windows displays. Select a display to share it, then select it again or close its panel to stop sharing. Lunette starts each run with display sharing off. A live display mirror takes clicks, drags, and wheel input on its display. Click an app in the mirror to direct typing and shortcuts to it while it has Windows foreground focus. Pausing the mirror also pauses its input.

For testing from the command line, `lunette.exe --list-windows` lists available titles and `lunette.exe --window-title "Exact Window Title"` starts capture of one matching window. The title must identify one window.

Monitor capture may ask for screen-sharing permission. Monitor titlebars can restart or stop a mirror and, with portal capture, choose monitors again. The wrist menu's Monitors group turns each monitor's mirror on and off, and a mirror turned off or closed stays off in later runs until it is turned on again. A window's close button asks its application to close. See the [monitor controls](../../lua/lunette-plugins/panels/monitors/README.md).

Workspaces show one configured tag at a time. The wrist menu offers configured workspace names. The [workspace plugin](../../lua/lunette-plugins/workspace/controller/README.md) describes selection and placement; the desktop example configures it.

## Audio backdrop

The [backdrop plugin](../../lua/lunette-plugins/environment/backdrop/README.md) can react to the system output mix and remains available without audio services. Audio capture does not change playback routing or volume. Its schema owns the options; [`examples/audio-backdrop`](../../examples/audio-backdrop) demonstrates independent audio consumers.

On Windows, system audio follows the default multimedia playback device. Per-application capture can follow a Lunette-launched app or the process behind a shared window. It includes audio from that process and its children and requires Windows build 20348 or later.

## Toolkit panels and notifications

The `theme` settings choose the starting light or dark mode and accent colour, whose contrast the theme guards; the [theme options](../../lua/lunette-plugins/ui/theme/config.luau) define them. A mode or accent chosen while lunette runs is a saved setting, which replaces those settings at the next start, as do the accessibility settings and the runtime manager's changes; the [runtime manager guide](runtime-manager.md#session-changes) describes saved settings. The `ui-host` settings turn touch with tracked fingertips and controller traversal on or off; the [host's options](../../lua/lunette-plugins/ui/host/config.luau) define them. The `notifications` settings set how long a toast stays, a multiplier for every timeout for users who need more time to read, and how many toasts show at once; the [notifications options](../../lua/lunette-plugins/ui/notifications/config.luau) define them. The accessibility setting for time to read and act multiplies the toast timeout as well, and each notification is announced for assistive plugins.

Plugin errors appear on the [error overlay](../../lua/lunette-plugins/diagnostics/error-display/README.md), a toolkit panel that shows each distinct error once with a count of its repeats. Its close button hides it until the next error, and the wrist menu's Error history action reopens every error it keeps. The `desktop/errors` settings set the panel's position and width, how many lines of each error show, how many errors the history keeps, and how many show on a page; the [overlay's options](../../lua/lunette-plugins/diagnostics/error-display/config.luau) define them.

Default appearance renders every toolkit panel with the standard controls and the base theme, ignoring any plugin that restyles or replaces them, while the accessibility settings still apply. It is the way back from a plugin that makes the interface unusable. The default appearance binding switches it on or off, and the wrist menu's Default appearance action does the same; the [bindings reference](bindings/ui-host.md) gives the binding's input. With default appearance on, the plugin manager is usable again to disable or reconfigure the plugin responsible. The `ui-host` setting `appearanceChord` turns the binding off, and its input stays reserved, so no other binding takes it.

## Pointer and panel appearance

The [laser provider](../../lua/lunette-plugins/input/laser/README.md) configures pointer behavior. Its `faceButtons` setting names the controller buttons that act as each hand's lower and upper face buttons, which the [bindings reference](bindings/README.md) names by role; the default suits Touch and Index controllers, and a controller without face buttons, such as a Vive wand, names other buttons there. The [panels provider](../../lua/lunette-plugins/panels/service/README.md) configures window rendering. Their schemas define the options.
