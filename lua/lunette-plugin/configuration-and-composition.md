# Configuration and composition

Plugin authors compose definitions into entries without depending on the shipped desktop. The [facade declarations](init.luau) own entry and patch types; [writing plugins](../../docs/plugins/writing-plugins.md) links checked compositions.

## Provider definitions and schemas

Configured modules expose `definition` with default settings and `define` for bound defaults or a name. Each activation resolves fresh settings. [Schemas](../../docs/plugins/configuration-schema.md) define merging: objects inherit field by field; other values replace, including empty collections. Runtime parsing remains necessary because the checker does not reject every invalid table shape.

Hooks receive normal arguments followed by `base`. Calling it retains default behavior; omitting it replaces behavior. Hooks run synchronously. Each provider documents its constraints.

## Compose entries and patches

`plugin.compose` validates and freezes an ordered entry list without starting it. Definition factories can run during composition and again at startup; they must have no side effects. Acquire resources only during activation.

Patches target existing ids or insert before, after, or at the end. Composition rejects duplicate ids or patches, missing targets, and contradictory changes. Typed configuration patches verify the target definition, preventing configuration from being checked against a different schema. [Desktop configuration](../../docs/users/desktop-configuration.md) describes desktop settings and patches.

## Start and manage a session

`management.start` resolves every entry's configuration before creating a runtime. Invalid settings prevent all activation; initializer or native acquisition failures remain activation-time errors. The id `composition` is reserved. The returned [composition service](../lunette-contracts/composition.luau) manages that entry list.

Invalid replacement settings leave a live activation undisturbed. Valid replacement ends it before starting the new one; replacement is not transactional. Recovery retries the last configuration observed active. `markGood` records every entry's configuration and enabled state as the last known good composition, replacing any earlier mark, and `lastGood` answers it; the caller decides when a composition is healthy, and the mark is kept in memory for the session. Restoring a removed entry creates a new instance from its retained definition and configuration. Cleanup failure quarantines the entry and retains its reservation until session restart.

The `saved` option keeps saved settings: an override of configuration fields for each entry id, which take precedence over the entry's configuration. At start, each saved field that fits its entry's schema applies, a field that does not is reported and kept, and an entry that fails to start with its saved fields starts again without them. `configure` and `recover` record the fields that differ from the entry's configuration, and a plugin records its own live changes with `context:save`, which answers false in a runtime without saved settings. A configured definition's `migrateSaved` rewrites the entry's saved fields from an earlier version, such as an id a later version renamed, before they apply at start; it receives only the saved fields, never the configuration, and the runtime writes what it answers. `savedSettings` lists every saved field with whether it applies, and `forgetSaved` removes fields and returns the entry to its configuration with those that remain. The [storage library](../lunette-plugins/storage/README.md#saved-settings) keeps the desktop's saved settings file.

Protection includes designated entries, their bound providers, and parent owners. Direct runtime mutations bypass this policy. Snapshots and broker inspection are detached observations that invoke no callbacks and drain no pending work. Native lifecycle planning belongs to the [runtime specification](../../docs/development/architecture.md#plugin-runtime).

Health policies use `observe` to read missing active provider names, runtime lifecycle flags, and a composition revision without copying bindings, effects, or inspection records. Active child providers count. The revision compares entry order, structural configuration values, and requested enabled state with the previous observation. Equivalent configuration values and provider restarts alone leave it unchanged. Compact entry values are reused while unchanged and remain available for callers that compare their own samples across intervening reads. Observations remain detached and read-only; `snapshot` and `entries` still provide fresh full inspection data.
