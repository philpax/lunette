# Application launcher

Entry `desktop/launcher` adds Applications to the [menu](../README.md), from the provider of the [applications contract](../../../lunette-contracts/applications.luau), which is the [desktop entries](../../session/desktop-entries/README.md) as shipped. Pointing at the row, or pressing it, opens a submenu of the host's desktop applications, grouped by their first freedesktop main category. A text field above the list filters it by name, and typing goes to the field while the submenu is open. Choosing an application starts it and closes the menu. Its first window takes the menu's place and orientation, at the panel's usual size, and joins the workspace that was active when the application started. The window opens there even if another workspace is active by then. Without a workspace provider, the launcher still supplies the menu pose. The menu pose takes precedence over a saved placement and the layout. A saved pin still applies. Later windows follow the ordinary rules.

A window is matched to its launch by the process that lunette attributes it to, or by its application id where another process connected for it. An X11 window belongs to the process of the X11 bridge. A launch stops waiting when that process exits or after 60 seconds, so an application that hands its window to an instance already running, or to a detached child, is placed by the ordinary rules. A launch holds its workspace against automatic removal until placement consumes the handoff, the process exits, or the launch expires. Explicit deletion still removes the workspace. A start that fails raises a warning notification, and so does an application that ends without a window. An application that ends well can have handed its window to another process, so the warning waits a few seconds for one, and a window that opens in that time cancels it.

An application starts in the directory that its desktop entry names, or in the home directory.

The open binding shows the same list on a panel of its own at the mouse cursor, or ahead of the head where the cursor is out of view, with the keys in its text field. The panel is there for one choice: choosing an application, Escape, a press elsewhere, and the binding again each close it, and the application's first window takes its place. The panel needs the toolkit; without it the submenu remains. The launcher is outside workspace membership.

The terminal binding opens a terminal centred on the cursor, or ahead of the head, in the active workspace. Applications in the menu starts the same terminal without a keyboard.

The `terminal` setting names the terminal. An application that expects one runs in the setting's command, to which its own command is appended, and the binding runs that command without its last flag. Without the setting, the launcher uses the first listed application in the `TerminalEmulator` category, and appends `-e` for an application that expects a terminal.

```luau
['desktop/launcher'] = { terminal = { 'foot', '-e' } },
```
