# Desktop configuration

The shipped desktop runs from a Luau configuration. Its `main.luau` starts `@lunette-desktop`; settings change built-in entries, and patches add, replace, or disable plugins. Plugin authors can use the same configuration to [compose their own plugins](../plugins/writing-plugins.md).

## Copy and check a configuration

```sh
lunette --dump-config DIR
# Edit DIR/main.luau.
lunette check DIR
lunette --config-path DIR
```

`--dump-config` writes the runnable configuration and a `.luaurc` for the installed modules. A `.luaurc` copied from the repository resolves the wrong paths beside an installed configuration. `lunette check` checks types without running plugins; starting the session validates settings and exercises behavior. With no custom configuration, lunette runs the shipped one directly.

The standard library is read-only: configuration code cannot patch `math`, `string`, `table`, or the other libraries, and assigning a global such as `type` or `pairs` raises an error. Plugins replace behaviour instead.

Sessions compile Luau functions to native code once they become hot, which reduces the CPU time of frequently run configuration and plugin code. Compilation runs on a worker thread, and the compiled code takes effect between frames. `lunette --luau-execution interpreter` runs the session interpreted instead, and a CPU or build without native compilation does so automatically and logs why.

## Settings

`desktop.run` accepts settings keyed by entry id. The [desktop composition](../../lua/lunette-desktop/init.luau) identifies those ids. Each plugin's configuration schema defines accepted values and defaults; its README describes use and controls. Unsupported or misspelt settings fail validation.

Settings keys and patch ids do not change with plugin directories. Configurations that import shipped modules directly use the [public import migration](../../lua/lunette-plugins/README.md); removed paths do not have compatibility aliases.

The UI toolkit removed settings that a configuration may still set, and these now fail validation. The `ui` entry and its settings are gone; the UI host's settings are under `ui-host`. The errors overlay, `desktop/errors`, no longer takes `textHeight`, `columns`, `background`, `foreground`, or `font`, because the toolkit's theme sets its text and colours. The empty-desktop hint, `desktop/hint`, is gone, so its settings and patches fail validation. The `themes`, `theme/standard`, `theme/arcade`, and `desktop/theme` entries are gone, with the Arcade theme and the Appearance menu, because one session theme now colours every surface. The `theme` entry now provides that theme, and the `mode` and `accent` settings move to it from `ui-host`. The `font` field of the `panels` style is gone too; its text uses the default face. The `keyboard` entry no longer takes `style`, `onKey`, or `drawKey`, because its keys are toolkit nodes; `keyUnit`, `gap`, and `legendSize` set the size and spacing of the keys and the size of their legends. Its `rows` and `layers` are replaced by `arrangements`, a list of named arrangements that each have rows and optional layers. Removing those keys from a configuration restores it.

[`examples/desktop/main.luau`](../../examples/desktop/main.luau) combines settings, workspaces, and local plugins. To run an example, copy its `main.luau` and adjacent modules into the directory created above, keeping the generated `.luaurc` and configuration files.

## Change the composition

Patches target an existing entry by id or insert a local plugin's `definition`. A replacement can include its configuration. Settings and patches cannot target the same id. [`examples/keyboard/main.luau`](../../examples/keyboard/main.luau) replaces a provider; [configuration and composition](../../lua/lunette-plugin/configuration-and-composition.md) states patch ordering and validation rules.

## Menu and keyboard

The wrist menu exposes session actions, including configuration reload, Recenter playspace, the [runtime manager](runtime-manager.md), accessibility, default appearance, and workspaces. These actions need no key chords. Reload applies source edits without closing applications. Recenter playspace remains listed with a single workspace and shows a disabled reason when the headset runtime cannot recenter. Availability refreshes each frame and is checked again before recentering. The action runs at the next input boundary and ends tracked grabs before pointing resumes. The reset changes the runtime's shared origin to the current horizontal head position and yaw while preserving floor height. Eligible Monado sessions use the runtime's STAGE origin, which can place an existing saved layout at different physical positions. Enabling Monado's `OXR_RECENTER_STAGE` remapping disables this support. World-space panels keep their stored poses and move with the reset origin, including panels in inactive workspaces; head- and wrist-attached content follows normally. The menu fades out as the wrist turns it away from the head, so it is not seen from behind or edge-on, and a faded menu takes no presses. Its `facing` option sets the angles.

Double-tapping the upper face button of the left controller, Y on Touch controllers and B on Index controllers, hides every panel, and double-tapping it again shows them. The wrist menu's Hide panels action does the same, and is the way to do it on a controller without that button. The wrist menu stays available while panels are hidden.

Focusing a UI text field shows the shared keyboard. Hiding it ends focus and keeps the text. The wrist menu's Keyboard action shows and hides it at any time. A key held down repeats. Shift, Ctrl, Alt, and Super apply to the next key when tapped, and to every key pressed while they are held, and Caps Lock stays on until it is pressed again. The `focus` entry's `repeatDelay` and `repeatRate` set how long a held key waits before it repeats and how often it repeats after, for the virtual keyboard and for applications' own keyboard input. The dropdown in the keyboard's header chooses between the 65% board, a full-size board, and a symbols and number pad, and the choice lasts across restarts. The `keyboard` entry's `keymaps` lists keyboard layouts to choose between, each with a name and the XKB `layout`, `variant`, and `options` it uses; with more than one, a second dropdown chooses between them. The chosen keymap applies to applications and to the physical keyboard as well as to the virtual keyboard's legends, and it lasts across restarts. A keymap with only a name is the desktop's own layout. On the 65% board, Fn switches to the function keys, grave, Insert, Home, End, Page Up, and Page Down, and a second press switches back. The keyboard moves, resizes, and bends as other panels do. The [keyboard plugin](../../lua/lunette-plugins/input/keyboard/README.md) describes layouts and replacement.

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

## Windows, monitors, and workspaces

On Windows, the wrist menu's Windows group lists visible application windows. Refresh window list updates the entries. Selecting a window opens its panel and leaves the other panels available. The default arc arranges unplaced windows around the current view whenever the layout changes. Dragging a window keeps it at the position where it was dropped. Select **Stop sharing** next to a captured window to remove its panel and keep the application open. A panel follows changes to the application window's size and closes when the application closes. The panel titlebar's close button asks Windows to close the application window.

Windows panel content accepts clicks and drags on exposed parts of the window. Clicking a window gives it focus for typing, shortcuts, and scrolling. Windows foreground focus can change outside VR. A covered point refuses pointer input, and text and shortcuts require the target window to hold foreground focus.

The Monitors group lists attached Windows displays. Select a display to share it, then select it again or close its panel to stop sharing. Lunette starts each session with display sharing off. A live display mirror takes clicks, drags, and wheel input on its display. Click an app in the mirror to direct typing and shortcuts to it while it has Windows foreground focus. Pausing the mirror also pauses its input.

For testing from the command line, `lunette.exe --list-windows` lists available titles and `lunette.exe --window-title "Exact Window Title"` starts capture of one matching window. The title must identify one window.

Grip carries a movable panel, the thumbstick changes its distance, and a second grip resizes it. Releasing grip saves placement. A titled panel, including a window or monitor titlebar, shows a gear labelled Settings left of close. While the input lock is active, a pointer-with-lock icon appears beside the gear; while the transform lock is active, a move-gizmo-with-lock icon does. Each quick icon unlocks its lock. An unlocked panel shows neither, and the Settings popup holds both toggles and the panel's bend and axis.

The input lock affects panel content only. Locked content blocks pointing to panels behind it and receives no pointer, touch, scroll, or routed keyboard input, while the header band and the Settings popup stay usable, so the panel can always be unlocked. An in-flight content press is cancelled and activates nothing. Locking releases held content input and focus; unlocking requires fresh input and restores no focus.

The transform lock stops user movement and resizing, including size: grip, a titlebar trigger drag, and a two-handed resize are refused, and a grab in flight ends. Owner placement, rules, and restore still position the panel. The locks are independent, so an input lock leaves spatial grabs available and a transform lock leaves content interactive.

Each of the bend and axis is shown on a 0 to 180 dial that snaps to 22.5 degrees, with a centre button that flips the sign; the numeric entry accepts any value in range. The bend is the signed angle the surface turns from the centre line to its edge, so 0 is flat and 180 is a half turn to each side. The values apply while a control is held and are saved on release or a valid numeric entry; closing the popup reverts an uncommitted change, and a panel whose stored bend exceeds the drawn limit keeps that stored value until a commit. The popup is parented to the panel, so it moves and turns with the panel, but a bend does not turn or move the control under the hand. Window, monitor, and toolkit panels all take a signed bend and a full axis, so a panel can bend towards or away from the viewer and about any axis in its plane. Properties are saved in one store and restored for windows, monitor mirrors, and toolkit panels; the curve and the axis are saved independently, so a creator curve keeps a stored axis and the reverse. A window uses a composition layer only for an untilted positive curve and only where the headset supports curved layers; a negative or tilted curve draws in the scene. The [interaction provider](../../lua/lunette-plugins/interaction/pointers/README.md) describes movement constraints.

Monitor capture may ask for screen-sharing permission. Monitor titlebars can restart or stop a mirror and, with portal capture, choose monitors again. The wrist menu's Monitors group turns each monitor's mirror on and off, and a mirror turned off or closed stays off in later sessions until it is turned on again. A window's close button asks its application to close. See the [monitor controls](../../lua/lunette-plugins/panels/monitors/README.md).

Workspaces show one configured tag at a time. The wrist menu offers configured workspace names. The [workspace plugin](../../lua/lunette-plugins/workspace/controller/README.md) describes selection and placement; the desktop example configures it.

## Audio backdrop

The [backdrop plugin](../../lua/lunette-plugins/environment/backdrop/README.md) can react to the system output mix and remains available without audio services. Audio capture does not change playback routing or volume. Its schema owns the options; [`examples/audio-backdrop`](../../examples/audio-backdrop) demonstrates independent audio consumers.

On Windows, system audio follows the default multimedia playback device. Per-application capture can follow a Lunette-launched app or the process behind a shared window. It includes audio from that process and its children and requires Windows build 20348 or later.

## Toolkit panels and notifications

The `theme` settings choose the starting light or dark mode and accent colour, whose contrast the theme guards; the [theme options](../../lua/lunette-plugins/ui/theme/config.luau) define them. A mode or accent chosen during a session is a saved setting, which replaces those settings at the next start, as do the accessibility settings and the runtime manager's changes; the [runtime manager guide](runtime-manager.md#session-changes) describes saved settings. The `ui-host` settings turn touch with tracked fingertips and controller traversal on or off; the [host's options](../../lua/lunette-plugins/ui/host/config.luau) define them. The `notifications` settings set how long a toast stays, a multiplier for every timeout for users who need more time to read, and how many toasts show at once; the [notifications options](../../lua/lunette-plugins/ui/notifications/config.luau) define them. The accessibility setting for time to read and act multiplies the toast timeout as well, and each notification is announced for assistive plugins.

Plugin errors appear on the [error overlay](../../lua/lunette-plugins/diagnostics/error-display/README.md), a toolkit panel that shows each distinct error once with a count of its repeats. Its close button hides it until the next error, and the wrist menu's Error history action reopens every error it keeps. The `desktop/errors` settings set the panel's position and width, how many lines of each error show, how many errors the history keeps, and how many show on a page; the [overlay's options](../../lua/lunette-plugins/diagnostics/error-display/config.luau) define them.

Default appearance renders every toolkit panel with the standard controls and the base theme, ignoring any plugin that restyles or replaces them, while the accessibility settings still apply. It is the way back from a plugin that makes the interface unusable. Holding both thumbstick clicks for a moment switches it on or off, and the wrist menu's Default appearance action does the same. With default appearance on, the plugin manager is usable again to disable or reconfigure the plugin responsible. The `ui-host` setting `appearanceChord` turns the chord off.

## Pointer and panel appearance

The [laser provider](../../lua/lunette-plugins/input/laser/README.md) configures pointer behavior. The [panels provider](../../lua/lunette-plugins/panels/service/README.md) configures window rendering. Their schemas define the options.

While the lunette desktop window has mouse input, the mouse aims a ray from the head through a cursor in the scene, and its buttons and wheel click and scroll whatever the cursor is over. The cursor appears after the mouse first moves and turns with the head. The `desktop/mouse-pointer` settings set the sensitivity, the cone the cursor stays within, the wheel's scroll and push scales, and the cursor's size, distance, and colours; the [mouse pointer's options](../../lua/lunette-plugins/input/mouse-pointer/config.luau) define them. The mouse is not captured from the host, so it reaches the scene only through the desktop window.
