# History

Producers, consumers, and replacement providers preserve these guarantees of the `lunette/history` service. The [history contract](../history.luau) owns signatures and the capability version. The [history provider](../../lunette-plugins/session/history/README.md) owns the undo and redo bindings and the Undo and Redo actions. [Undo](../../../docs/development/ui/manipulation.md#undo) records the design and its rationale, and [Undo and redo](manipulation.md#undo-and-redo) states how the interaction service records and applies manipulation entries. The [bindings reference](../../../docs/users/bindings/history.md) owns the default bindings.

The history is one linear, bounded list of undoable changes for the whole desktop. The history service holds it, and no producer owns it. The interaction service is one producer among several.

## Entries

An entry represents one committed operation. It carries a user-facing label, an optional coalescing key, and one or more changes. Each change carries:

- The name and version of its kind.
- Its subject, identified by a stable identity, such as a placement key or a window identity, and never by a handle.
- The before and after values of only the components that changed.

An entry is plain data. Plain data holds no functions, userdata, threads, metatables, or cycles, so it serialises without loss. A handle and a LÖVR math object such as a `Mat4` are userdata, so an entry holds neither.

## Kinds

A plugin declares a kind with a typed declaration that holds a name, a version, and a schema from the [contract schemas](../schemas/README.md) for the kind's values. The declaration carries the Luau type of the values, so the checker types the producer's record call and the handler's apply callback against the same shape. The version identifies the shape of the values. The service applies an entry only through a handler of the entry's kind name and version, and it refuses an entry of another version with a reason.

The service validates an entry's values against the kind's schema when the entry is recorded and again before the entry is applied. It refuses a record whose values are not plain data or do not match the schema, and it refuses to apply an entry whose values no longer match.

The owner of a kind registers one handler for it. The handler has two operations and an optional hook:

- Check reports whether an entry can be applied now. It answers ready, a refusal with a reason, such as the subject being hidden or locked, or the subject's values having changed since the entry was recorded, or that the subject has closed. A closed answer is a closure report, as [Closed subjects](#closed-subjects) describes, and the undo or the redo continues with the next entry.
- Apply applies the entry's before or after values through the producer's normal path. A manipulation entry applies as a session that commits at once. Apply also receives a callback through which the producer reports the values that the subject settled on, when they differ from the values applied, such as the size that a window's client commits in answer to an undone resize. The reported values replace the side of the change that the application took, so the entry expects them when it applies in the other direction. The callback stays valid after apply returns, validates the values as a record does, and does nothing once the change has left the history.

- Settle lets the producer commit pending changes before an undo or a redo picks its entry, such as a live manipulation session that is still coalescing. The service calls the settle of every registered handler once per request, in registration order, before it chooses the entry, so the history records the pending changes first. A record made while settling is recorded as any other record is, so it discards the entries after the position, and a redo that follows finds nothing to redo. A handler whose owner has ended does not settle.
- Pending reports a change that the producer has committed and cannot record yet, such as a resize that waits for its client. After the settles and before it chooses the entry, the service asks the pending check of every registered handler, in registration order, and refuses the undo or the redo with the first reason given, whichever producer's entry is next. The change that the producer records later is the newest, so no entry of any producer applies ahead of it, and its record discards the entries a redo would apply.

The service calls each handler operation under a protected call. An error in check, apply, or pending becomes a refusal with the error as its reason, and the service reports the error. An error in settle is reported, and the undo or the redo proceeds. An undo or a redo requested while the handlers settle is refused, as one requested while an entry applies is.

When the owner of a handler ends, the kind becomes unavailable. The service keeps the kind's entries and refuses them, with a reason, until an owner registers a handler for the kind again, as the producer does when the plugin manager starts it again.

## Recording

A producer records an entry after its change commits, never while the change is in progress. A group of changes occupies one history entry. For example, a [group manipulation](manipulation.md#undo-and-redo) records a change for each eligible member under that member's own stable identity. Undo reverts those changes together, and redo reapplies them together. The service applies an entry only when every change in it is ready. A group changes each subject of a kind once. If applying one change raises an error, the service applies the changes that already succeeded in the opposite direction, newest first, and refuses the entry.

A record whose coalescing key equals the key of the newest entry, within the merge interval of that entry's last record, merges into that entry: the entry keeps its before values, takes the new after values and the new label, and adds the changes of subjects that it did not hold. An undo or a redo ends the merging, so the next record makes a new entry. The key serves a producer whose changes are separate commits. Consecutive nudges and wheel notches on one target do not use it, because they extend one live manipulation session that records one entry, as [Coalescing](manipulation.md#coalescing) states.

While an undo or a redo applies, the service records nothing, and it refuses another undo or redo. The producer's normal path records its own changes, so this rule keeps an applied entry from adding an entry.

## Undo and redo

The history has a position. Undo applies the before values of the entry before the position and moves the position back. Redo applies the after values of the entry after the position and moves the position forward. Each first checks the entry, applies it only when the check reports ready, and validates its values before applying them.

Undo never skips an entry. When an entry is refused, undo stops at it, the position does not move, and the service reports the refusal with its reason. Undo continues from that entry once the reason no longer applies. Redo follows the same rule.

A new record discards the entries after the position. When the history is full, a new record discards the oldest entry.

## Closed subjects

When a subject closes or is destroyed, its producer reports the closure to the history service, and the service drops that subject's changes from every entry and every entry left without a change. A grouped entry with other subjects stays in the history. The remaining entries keep their order and their places on either side of the position. A producer that learns of a closure only when it checks an entry, such as a producer that was stopped when the subject closed, reports it by answering that the subject has closed. A closed panel therefore never blocks undo. A hidden subject is not closed: its entries stay, and the check refuses them with a reason while the subject stays hidden.

## Lifetime

The history survives a plugin restart, in which the plugin manager stops the history provider and starts it again. The provider keeps its entries and its position in state that its factory holds across activations, as [panel persistence](../../lunette-plugins/layout/persistence/README.md) does for the loaded arrangement and the window slots. While a producer is stopped, its entries stay in the history and are refused with a reason until it registers its handler again.

A source reload clears the history, because it clears module state and no mechanism carries Lua data across it. The factory state that holds the entries ends with the module state.

The history does not persist across runs. Entries are versioned, schema-validated plain data, so a persistent store can save and restore them without a change to any kind.

Inspection reports the entries, the position, and the availability of each kind, and it invokes no handler.

## Bindings and menu actions

The history provider registers the undo and redo bindings with the bindings service, as [Bindings](manipulation.md#bindings) requires. It contributes Undo and Redo actions to the wrist menu and to the panel context menu through the [menu contract](../menu.luau), and each action shows the label of the entry that it would apply. [Menu contributions](manipulation.md#menu-contributions) lists the other contributors to the panel context menu.
