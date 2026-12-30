# Policy services

Consumers and replacement providers preserve these guarantees. The [contract declarations](.) own service shapes and versions; chooser algorithms and configuration defaults belong to implementations.

## Brokers

Change listeners belong to owners, and one listener's failure does not stop others. Inspection invokes no plugin callbacks.

Key chord bindings match exactly the named modifiers and consume matching presses, repeats, and raising callbacks. A binding runs again for a repeat only where it opts in to repeats, and only while it still matches the chord, so a repeat follows the host's key repeat settings. They run in [the binding phase](docs/input.md#frame-dispatch) before client delivery. The broker leaves every chord that no plugin binds to delivery, unless a claim gives lunette the keys. [Input](docs/input.md#claims-on-the-keys-and-the-mouse) states what the leader arms, which keys a claim gives to the host desktop or to lunette, and when a pressed modifier is withheld. A broker that stops disarms and withholds nothing further, so an outage does not disable typing. A session that holds key routing receives keys before the broker. [Bindings](docs/manipulation.md#bindings) states the registration, context, shadowing, reservation, refusal, and inspection rules for bindings of every input method. Menu actions are data, not rendered controls; invocation through a listed token refuses an action that replaced it under the same id. Removed actions cannot be updated.

Layouts arrange caller-supplied live panels without owning panels or tags. The caller decides when to apply them, including repeated application of continuous layouts. Separate registration permits several layouts under one capability.

## Laser

A hand has one live laser owner. Attaching another owner raises.

## Tags

A tag lives while any owner holds it. Membership requires an owner addition and no owner exclusion; owners can remove only their own membership. Panel removal drops membership without a tag-change notification, so consumers also follow panel lifetime. Selection uses the latest live owner override and reveals the previous selection on disposal. Creation, destruction, selection, and membership changes notify listeners.

## Workspaces

A workspace has a stable id and an optional name. A workspace listing carries no order or position. The service reports the workspaces of a panel as a set. A replacement provider can support multiple memberships. Pinning is independent of the membership query. The service operates on top-level surfaces from the native panel registry and from the toolkit host.

A grouped assignment or pin operation validates all targets before changing any membership. It records one undo entry. A send to a new workspace creates the workspace and assigns its first members without activating it. The deletion destination query reports the workspace that receives the deleted workspace’s members.

A carry moves its panels with every change of the active workspace, before visibility changes, so a switch never hides them. It leaves pinned panels and panels outside workspaces alone, and it keeps the workspaces that its panels came from. A commit keeps each panel where the carry took it and records the changes as one undoable change, which joins the newest history entry when both have the same coalescing key. A cancellation, and the end of the owner, return each panel that is still in the active workspace to the workspace it came from. A panel that was sent elsewhere or pinned meanwhile stays there.

A hold belongs to its owner. It prevents automatic removal until disposal or owner teardown and does not prevent explicit deletion. Activation, membership changes, and changes to the workspace set or names notify listeners. The [shipped provider](../lunette-plugins/workspace/service/README.md) defines the desktop's membership and visibility policy.

## Workspace grid

The grid gives each workspace one cell with integer coordinates in three dimensions, and a cell holds at most one workspace. It is a contract of its own, so a session without a spatial arrangement carries no positions, and the workspace contract holds none. A workspace without a cell takes the free cell nearest the active workspace. A workspace that was just created is active before it has a cell, and takes the free cell nearest the workspace that was active before it. Equal distances resolve in a fixed order. A workspace that no longer exists gives up its cell. Listeners run after the mapping holds its new value. Consumers read a cell when they need it, because a removed workspace has none.

## Workspace slide

The slide performs a switch and animates it. The active workspace changes before the operation returns. The provider changes no pose, records no undo entry, and saves nothing for the animation. While it runs, the incoming panels are hidden through owner-scoped effects and take no input, and keyboard focus reaches the incoming workspace as they show. The provider shows the final state at once when it cannot animate, when another switch begins, and when it stops. A consumer connects to the slide optionally and switches through the workspace contract without it.

## Rules and placement

Rule sources merge in ascending precedence; higher precedence wins conflicts. [Vocabulary](vocabulary.luau) names shipped positions. Source names reject live collisions. Unsupported match keys raise; unresolved property keys pass through. Rules remain independent of panels and tags.

Placement joins resolved rules, panels, and tags. Request values override rules, then defaults fill gaps. Placement ends with its effect, owner, or panel. Mapping properties to panel options remains provider policy.

## Errors

The error service retains the latest report. Reports raised during listener delivery update it without another delivery round, preventing a failing presenter from feeding itself. Listener failures still reach the native error boundary. Presentation belongs to consumers.

## Pacing and scale

Choosers are pure and resource-free. Callers create one per window or output, supply observations, and apply the answer. Services read no scene and change no native settings. Algorithms and thresholds are not contract guarantees.
