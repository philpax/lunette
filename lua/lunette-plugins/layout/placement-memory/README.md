# Placement memory

The `desktop/placement-memory` entry remembers where the user leaves each surface that declares a placement key. Dropping such a surface saves its pose relative to the [workspace frame](../../session/workspace-frame/README.md), and its width in metres when it can be scaled, in the entry's saved settings. The entry saves these poses under new keys that carry a format field, and it reads a pose saved under the earlier keys, which hold runtime-space poses, by treating the default workspace frame as its reference. The [saved settings](../../storage/README.md#saved-settings) writer keeps keys that it does not recognise, so an older lunette that saves this entry's settings keeps the new keys. The first time a surface with that key is offered in an activation, it returns to the saved placement, so it survives reloads and restarts.

Grabbable world panels from the [UI host](../../ui/host/README.md) use their panel name as the key, and the keyboard display's keyboard uses `desktop/keyboard`. Window and monitor panels have no key: [arrangement persistence](../persistence/README.md) saves them, matching windows by application id and slot. Forgetting the entry's saved settings in the runtime manager returns keyed surfaces to their owners' placement.

[Options](config.luau) · [Surface contract](../../../lunette-contracts/vocabulary.luau)
