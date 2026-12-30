# Application launcher

Entry `desktop/launcher` adds Applications to the [menu](../README.md), from the provider of the [applications contract](../../../lunette-contracts/applications.luau), which is the [desktop entries](../../session/desktop-entries/README.md) as shipped. Pointing at the row, or pressing it, opens a submenu of the host's desktop applications, grouped by their first freedesktop main category. A text field above the list filters it by name, and typing goes to the field while the submenu is open. Choosing an application starts it and closes the menu, and its first window takes the menu's place and orientation, at the panel's usual size. That place takes precedence over a saved placement and the layout. Later windows follow the ordinary rules.

A window is matched to its launch by the process that lunette attributes it to, or by its application id where another process connected for it. An X11 window belongs to the process of the X11 bridge. A launch stops waiting when that process exits or after 60 seconds, so an application that hands its window to an instance already running, or to a detached child, is placed by the ordinary rules. A start that fails raises a warning notification, and so does an application that ends without a window. An application that ends well can have handed its window to another process, so the warning waits a few seconds for one, and a window that opens in that time cancels it.

An application that expects a terminal runs in the `terminal` setting's command, to which its own command is appended. Without the setting, the launcher uses the first listed application in the `TerminalEmulator` category and appends `-e`.

```luau
['desktop/launcher'] = { terminal = { 'foot', '-e' } },
```
