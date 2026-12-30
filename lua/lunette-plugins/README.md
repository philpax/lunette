# Shipped plugins

The shipped tree contains independent plugin leaves in responsibility categories. Categories group plugins and public libraries without activation entries. The [desktop composition](../lunette-desktop/init.luau) selects entries and startup order; configurations compose or replace leaves independently. [Plugin authoring](../../docs/plugins/writing-plugins.md), the [plugin facade](../lunette-plugin/README.md), and [service contracts](../lunette-contracts/README.md) define composition and runtime access. [Desktop configuration](../../docs/users/desktop-configuration.md) defines user workflows.

## Categories

- [Audio](audio/README.md): PCM capture and shared spectral analysis.
- [Diagnostics](diagnostics/README.md): Error reporting, retention, and presentation.
- [Environment](environment/README.md): Background rendering.
- [Graphics](graphics/README.md): Caller-owned drawing mechanisms.
- [Input](input/README.md): Key bindings and routing, virtual keyboards, controller attachment and gain, the mouse cursor, the [host capture](input/host-capture/README.md) presentation, entry `desktop/capture`, and the [bindings panel](input/bindings-panel/README.md), entry `desktop/bindings`.
- [Interaction](interaction/README.md): Surface offers, pointer gestures, manipulation sessions, and drops.
- [Layout](layout/README.md): Layout registration, arrangement, and persistence.
- [Lifecycle](lifecycle/README.md): Failure-complete cleanup operations.
- [Manipulation](manipulation/README.md): Direct grab, keyboard chords, selection, the gizmo, the inspector, snapping, and frame handles.
- [Menu](menu/README.md): Action registration, the wrist menu, and the [application launcher](menu/launcher/README.md), entry `desktop/launcher`.
- [Pacing](pacing/README.md): Window-rate recommendations and application.
- [Panels](panels/README.md): Panel creation, rendering, decorations, and monitor mirrors.
- [Registration](registration/README.md): Caller-owned listeners and named values.
- [Scale](scale/README.md): Output-scale recommendations and application.
- [Session](session/README.md): Frame dispatch, the workspace frame, the undo [history](session/history/README.md), entry `history`, session actions, the host's [desktop entries](session/desktop-entries/README.md), entry `applications`, and runtime management.
- [Storage](storage/README.md): Saved settings and versioned files.
- [UI](ui/README.md): The UI host, standard kinds, components, notifications, and accessibility.
- [Window](window/README.md): Rules, placement, and adoption.
- [Workspace](workspace/README.md): Panel tags, workspace visibility, and the list and cube switchers.

## Public imports

A leaf's entry and its `config` module, where present, are public. Other imports target only the documented category libraries and extensions; remaining production modules are private to their owner. Colocation grants no private access. Entry imports expose definitions or constructors, not live services. Consumers import a [contract](../lunette-contracts/README.md) and use `context:require` for service access. Shared validation belongs in [contract schemas](../lunette-contracts/schemas/README.md), without provider imports or resource acquisition.

Category libraries activate no plugins and register no services. A library is one module, or a directory whose `init.luau` is the public module and whose other modules are private to that library. The [manipulation category](manipulation/README.md#category-libraries) keeps the geometry that its mechanisms share in such libraries, so a mechanism imports a library rather than another mechanism. Calls receive data, passes, callbacks, contexts, or owners from the caller. Resource-producing calls use the supplied context or caller-owned cleanup, under each category's guarantees. Imports acquire no module-level resources and remain safe across source reload.

Entry ids, contract ids, and settings keys remain separate from module paths. The `desktop/pacing` entry uses `@lunette-plugins/pacing/controller`; the `desktop/persistence` entry provides `lunette/arrangement` through `@lunette-plugins/layout/persistence`. The keyboard display keeps the entry id `desktop/keyboard` at `@lunette-plugins/input/keyboard-display`. A path change does not rename a settings patch or a service contract.

## Public entry migration

The hierarchy is a clean break. Removed paths have no forwarding modules or compatibility aliases. The previous-path column names paths relative to the plugin root, without the alias prefix. The new-path column names supported imports. Existing `config` imports follow the same move where the leaf declares a configuration module; leaves without one do not gain one. Entry ids, contract ids, settings keys, saved formats, and activation order remain unchanged.

| Previous entry path | Public entry import |
| --- | --- |
| `audio` | `@lunette-plugins/audio/capture` |
| `audio-analysis` | `@lunette-plugins/audio/analysis` |
| `errors` | `@lunette-plugins/diagnostics/error-stream` |
| `desktop/errors` | `@lunette-plugins/diagnostics/error-display` |
| `desktop/backdrop` | `@lunette-plugins/environment/backdrop` |
| `bindings` | `@lunette-plugins/input/bindings` |
| `focus` | `@lunette-plugins/input/focus` |
| `desktop/input` | `@lunette-plugins/input/physical-routing` |
| `keyboard` | `@lunette-plugins/input/keyboard` |
| `keyboard-display` | `@lunette-plugins/input/keyboard-display` |
| `laser` | `@lunette-plugins/input/laser` |
| `desktop/pointing` | `@lunette-plugins/input/hand-pointers` |
| `surfaces` | `@lunette-plugins/interaction/surfaces` |
| `interaction` | `@lunette-plugins/interaction/pointers` |
| `drops` | `@lunette-plugins/interaction/drops` |
| `layouts` | `@lunette-plugins/layout/catalog` |
| `layout/arc` | `@lunette-plugins/layout/arc` |
| `desktop/arrange` | `@lunette-plugins/layout/arrange` |
| `arrangement` | `@lunette-plugins/layout/persistence` |
| `menu` | `@lunette-plugins/menu/action-registry` |
| `desktop/menu` | `@lunette-plugins/menu/wrist-menu` |
| `pacing` | `@lunette-plugins/pacing/service` |
| `desktop/pacing` | `@lunette-plugins/pacing/controller` |
| `panels` | `@lunette-plugins/panels/service` |
| `desktop/render` | `@lunette-plugins/panels/renderer` |
| `desktop/decorations` | `@lunette-plugins/panels/decorations` |
| `desktop/monitors` | `@lunette-plugins/panels/monitors` |
| `scale` | `@lunette-plugins/scale/service` |
| `desktop/scale` | `@lunette-plugins/scale/output-controller` |
| `frame` | `@lunette-plugins/session/frame` |
| `desktop/actions` | `@lunette-plugins/session/menu-actions` |
| `desktop/manager` | `@lunette-plugins/session/plugin-manager` |
| `theme` | `@lunette-plugins/ui/theme` |
| `rules` | `@lunette-plugins/window/rule-resolver` |
| `desktop/rules` | `@lunette-plugins/window/configured-rules` |
| `placement` | `@lunette-plugins/window/placement` |
| `adoption` | `@lunette-plugins/window/adoption` |
| `desktop/adoption` | `@lunette-plugins/window/adoption-controller` |
| `tags` | `@lunette-plugins/workspace/tags` |
| `desktop/workspaces` | `@lunette-plugins/workspace/service` |
| `desktop/workspace-menu` | `@lunette-plugins/workspace/menu` |

The [workspace frame provider](session/workspace-frame/README.md), `@lunette-plugins/session/workspace-frame` with the entry `workspace-frame`, replaces `@lunette-plugins/session/playspace-recenter` and its `desktop/recenter` entry. It is a replacement rather than a move: the entry id changes, and the recenter action resets the workspace frame and, where the runtime supports it, the runtime origin, as the provider's README describes. A configuration that disables or replaces `desktop/recenter` names `workspace-frame` instead. The recenter action's id changes from `desktop/playspace/recenter` to `workspace-frame/recenter`. The wrist menu shows a shortcut under the earlier id as the recenter action; it rewrites saved settings that name the earlier id at the start of a session, and maps an id configured in `main.luau` without saving it.

`@lunette-plugins/workspace/service` replaces `@lunette-plugins/workspace/controller` under the same `desktop/workspaces` entry. The entry provides `lunette/workspaces`. The `follow` setting no longer exists. The `desktop/workspace-menu` entry owns the wrist-menu actions.

## Library, schema, and extension migration

Removed helper paths map to exact public libraries. Stable values map to neutral contract schemas. Editable author configuration remains separate from stable value validation and runtime resource creation.

| Previous path or use | Supported boundary |
| --- | --- |
| `cleanup` | `@lunette-plugins/lifecycle/cleanup` |
| `listeners` | `@lunette-plugins/registration/listeners` |
| `registry` | `@lunette-plugins/registration/registry` |
| `protected` | `@lunette-plugins/diagnostics/protected-call` |
| `desktop/logging` | `@lunette-plugins/diagnostics/desktop-logging` |
| `pass-state` | `@lunette-plugins/graphics/pass-state` |
| `client-pixels` | `@lunette-plugins/graphics/client-pixels` |
| `theme/rounded-geometry` | `@lunette-plugins/graphics/rounded-geometry` |
| `theme/drawing` | `@lunette-plugins/graphics/rounded-drawing` |
| `theme/frame-style` | `@lunette-contracts/schemas/frame-style` |
| `rules/policy` shared value validation and field classification | `@lunette-contracts/schemas/rules` |
| `interaction/picking` | `@lunette-plugins/interaction/picking` remains a public library. |
| `layout/arc/geometry` | `@lunette-plugins/layout/arc/geometry` remains a public extension. |
| `keyboard/draw` legend drawing and `keyboard/board` hook types | Visual and kind overrides of `keyboard/key` through the [UI host](input/keyboard/README.md#customisation) |

Only the named uses migrate to public exports. Rendering internals, rule evaluation, and other former implementation imports have no public replacement. A consumer uses a contract service or a configured callback instead of following an implementation path into its new location.
