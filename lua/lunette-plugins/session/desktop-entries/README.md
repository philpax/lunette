# Desktop entries

Entry `applications` lists the applications that the host's freedesktop desktop entries describe, through the [applications contract](../../../lunette-contracts/applications.luau). The [launcher](../../menu/launcher/README.md) shows them. Another provider of the contract, such as one with a fixed list, replaces this one without a change to the launcher.

The provider needs nothing from the native layer that other plugins do not use. Lua cannot read the environment, so a shell prints the variables that name the data directories, the locale, and the desktop. LÖVR's filesystem then mounts each `applications` directory in turn, and the provider reads a few files in each update, so a scan of a hundred entries spreads over a quarter of a second. The first data directory that has an entry decides, also when it hides the application. The names follow the user's locale.

An entry is listed also when its `TryExec` program is missing, because finding a program takes the host's search path. Starting it then fails with a reason. A host without a shell or desktop entries, such as Windows, lists nothing.
