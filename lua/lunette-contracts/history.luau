-- The desktop-wide undo history: the kinds that producers declare, the handlers that check and apply their entries, and
-- one linear, bounded list of entries with a position. docs/history.md states the guarantees.

local plugin = require '@lunette-plugin'
local schema = require '@lunette-plugin/schema'
local inspection = require '@lunette-contracts/inspection'

local history = {}

export type Owner = plugin.Owner

-- A kind's declaration: its name, the version of its values' shape, and the schema that its values validate against.
-- The witness carries the values' type, so a record of the kind and the kind's handler agree on it.
export type Kind<V> = {
  read name: string,
  read version: number,
  read schema: schema.Schema<any, V>,
  read witness: (V) -> V,
}

-- The schema is a descriptor from `@lunette-plugin/schema` whose output type is the kind's values type.
export type KindSpec<V> = {
  read name: string,
  read version: number,
  read schema: schema.Schema<any, V>,
}

-- One change to one subject. A subject is a stable identity, such as `window/<id>` or `toolkit/<placement key>`, and
-- never a handle. `history.change` makes a change from a kind, so the values have the kind's type.
export type Change = {
  read kind: Kind<unknown>,
  read subject: string,
  read before: unknown,
  read after: unknown,
}

export type Values<V> = {
  read subject: string,
  read before: V,
  read after: V,
}

export type Record = {
  -- Names the change after Undo or Redo, such as `move Firefox`.
  read label: string,
  -- One change, or a group of changes that one undo reverts together. A group names each subject of a kind once.
  read changes: { read [number]: Change },
  -- A record with the newest entry's key, within the coalescing interval of that entry's last record, merges into it.
  read coalesce: string?,
}

-- What a record did: it added an entry, merged into the newest entry, or was suppressed because an undo or a redo was
-- applying.
export type Recorded = 'recorded' | 'merged' | 'suppressed'

export type Direction = 'undo' | 'redo'

-- One change of an entry that undo or redo applies. The subject holds `from` before it applies and takes `to`: an
-- undo goes from the after values to the before values, and a redo goes back.
export type Application<V> = {
  read direction: Direction,
  read subject: string,
  read from: V,
  read to: V,
}

-- A check's answer. A closed subject has closed or been destroyed, which drops its entries as `close` does.
export type Readiness = { read kind: 'ready' } | { read kind: 'refused', read reason: string } | { read kind: 'closed' }

-- Replaces the values that an applied change took, for a subject that settles on other values than `to`, such as a
-- window whose client commits another size than the one asked of it. The entry then expects the settled values when
-- it applies in the other direction. Raises for values that are not plain data or do not match the kind's schema, and
-- does nothing once the change has left the history.
export type Settled<V> = (V) -> ()

-- Check and apply run under a protected call, and an error in either becomes a refusal with the error as its reason.
export type Handler<V> = {
  read check: (Application<V>) -> Readiness,
  -- Applies `to` through the producer's normal path. A producer whose subject settles later, or on other values,
  -- reports what it settled on through `settled`, which stays valid after apply returns.
  read apply: (Application<V>, Settled<V>) -> (),
  -- Runs before every undo and redo picks its entry, so the producer commits pending changes, such as a coalescing
  -- session, and the history records them first. The records that it makes are recorded normally, so they discard the
  -- entries after the position as any new record does. It runs under a protected call, and an error is reported and
  -- does not stop the undo or the redo.
  read settle: (() -> ())?,
  -- Answers why a change that the producer has committed and not recorded yet, such as a resize that waits for its
  -- client, holds every undo and redo, or nil when none does. The service asks every registered handler after the
  -- settles and before it picks an entry, so no entry applies ahead of the change. An error refuses the undo or the
  -- redo with the error as its reason.
  read pending: (() -> string?)?,
}

-- An empty history has no entry in the direction asked for.
export type Outcome =
  { read kind: 'applied', read label: string }
  | { read kind: 'refused', read label: string, read reason: string }
  | { read kind: 'empty' }

export type ChangeView = {
  read kind: string,
  read version: number,
  read subject: string,
  read before: unknown,
  read after: unknown,
}

export type EntryView = {
  read label: string,
  read coalesce: string?,
  read changes: { read [number]: ChangeView },
}

-- A kind that a handler serves or an entry names. `version` is the version that the kind's handler applies.
export type KindView = {
  read name: string,
  read available: boolean,
  read version: number?,
}

export type View = {
  -- Oldest first. Undo applies the entry at the position, and redo applies the entry after it.
  read entries: { read [number]: EntryView },
  read position: number,
  read kinds: { read [number]: KindView },
}

-- Runs after the entries, the position, or the availability of a kind change.
export type Listener = { read run: () -> () }

export type Service = {
  -- Registers the handler of a kind for the owner's lifetime. Raises while another owner's handler serves the kind.
  read handle: <V>(Service, Owner, Kind<V>, Handler<V>) -> plugin.Effect,
  -- Raises for a record whose values are not plain data or do not match their kind's schema.
  read record: (Service, Owner, Record) -> Recorded,
  -- Reports that a subject has closed or been destroyed, which drops its changes from every entry.
  read close: (Service, Owner, string) -> (),
  read undo: (Service) -> Outcome,
  read redo: (Service) -> Outcome,
  -- Invokes no handler.
  read view: (Service) -> View,
  read onChanged: (Service, Owner, Listener) -> plugin.Effect,
  read inspect: (Service) -> inspection.Snapshot,
}

export type Capability = plugin.Capability<Service>

history.capability = plugin.capability<<Service>> { name = 'lunette/history', version = 3 }

local READY: Readiness = table.freeze { kind = 'ready' :: 'ready' }
local CLOSED: Readiness = table.freeze { kind = 'closed' :: 'closed' }
history.READY = READY
history.CLOSED = CLOSED

function history.refused(reason: string): Readiness
  if type(reason) ~= 'string' or reason == '' then
    error('history: a refusal has a reason', 2)
  end
  return table.freeze { kind = 'refused' :: 'refused', reason = reason }
end

local KIND_FIELDS: { [string]: boolean } = { name = true, version = true, schema = true }
-- Schema nodes whose values are not plain data.
local OPAQUE: { [string]: boolean } = { callback = true, custom = true }

-- Answers the first node in the tree whose values are not plain data.
local function opaque(node: schema.Metadata): string?
  if OPAQUE[node.kind] then
    return node.kind
  end
  local child = node.child
  if child then
    local found = opaque(child)
    if found then
      return found
    end
  end
  for _, field in node.fields or {} do
    local found = opaque(field)
    if found then
      return found
    end
  end
  for _, alternative in node.alternatives or {} do
    local found = opaque(alternative)
    if found then
      return found
    end
  end
  return nil
end

-- `history.kind<<Values>> { ... }` names the values type, which the schema's output type must equal. The schema admits
-- only plain data.
function history.kind<V>(spec: KindSpec<V>): Kind<V>
  if type(spec) ~= 'table' then
    error('history: a kind is declared with a table, not a ' .. type(spec), 2)
  end
  for field in spec :: any do
    if not KIND_FIELDS[field] then
      error('history: ' .. tostring(field) .. ' is not a kind field', 2)
    end
  end
  local name, version = spec.name, spec.version
  if type(name) ~= 'string' or name == '' then
    error('history: a kind has a name', 2)
  end
  if type(version) ~= 'number' or version < 1 or version % 1 ~= 0 or version == math.huge then
    error('history: the kind ' .. name .. ' has a positive whole version', 2)
  end
  -- Wrapping rejects a value that is not a schema descriptor.
  local ok, problem = pcall(schema.optional, spec.schema)
  if not ok then
    error('history: the kind ' .. name .. ' has a schema descriptor: ' .. tostring(problem), 2)
  end
  local descriptor = spec.schema
  local found = opaque(descriptor.inspect())
  if found then
    error('history: the kind ' .. name .. ' has a ' .. found .. ' schema, whose values are not plain data', 2)
  end
  return table.freeze {
    name = name,
    version = version,
    schema = descriptor,
    witness = function(value: V): V
      return value
    end,
  }
end

-- Makes a change of the kind, typed by it. The service validates the values when the change is recorded.
function history.change<V>(kind: Kind<V>, values: Values<V>): Change
  return table.freeze {
    kind = (kind :: any) :: Kind<unknown>,
    subject = values.subject,
    before = values.before :: unknown,
    after = values.after :: unknown,
  }
end

return history
