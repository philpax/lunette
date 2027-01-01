-- The state that the parts of one activation's sessions share: the live records and their indexes, the registered
-- stages, the session that holds key routing, and the input methods last reported to the host as driving sessions.
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local contracts = require '@lunette-contracts/interaction'
local groupTarget = require '../group-target'

local state = {}

type Owner = contracts.Owner
type Pointer = contracts.Pointer
type Session = contracts.Session
type Control = contracts.SessionControl
type Target = contracts.Target
type TargetState = contracts.TargetState
type Component = contracts.Component
type Constraint = contracts.Constraint

-- A committed change of one target. An `anchored` one moved the target only to keep the edges that its size left in place.
export type Change = {
  read target: Target,
  read before: TargetState,
  read after: TargetState,
  read anchored: boolean?,
}

-- What sessions need from the pointers of the same activation.
export type Host = {
  read context: plugin.Context,
  -- The kind of a live pointer of this activation that has no session, or nil for any other pointer.
  read kindOf: (Pointer) -> contracts.InteractorKind?,
  -- Binds a pointer to the session and cancels its gestures, answering whether the pointer stayed live and bound.
  read bind: (Pointer, Session) -> boolean,
  read unbind: (Pointer) -> (),
  -- Publish a session's hover phase after a proposal that it applied, and a commit's drop phase with the drop of the
  -- target's surface. `observed` answers whether any phase observer listens, so a session builds a hover phase only
  -- for one.
  read observed: () -> boolean,
  read hover: (Session, TargetState) -> (),
  read dropped: (Target, TargetState) -> (),
  -- Runs after a session that changed its target commits, with the changed components' values at its start and at
  -- the commit, whether the session moved a group, and the key that its history entry coalesces under.
  read committed: ({ read [number]: Change }, boolean, string?) -> (),
  -- Runs when the input methods that drive live sessions change, or whether a session holds key routing. A session
  -- that the keyboard drives, which holds key routing without an interactor, counts as the mouse and keyboard.
  read driven: ({ bindings.Method }, boolean) -> (),
  -- Whether Escape cancels the session that holds key routing now.
  read cancels: () -> boolean,
  -- How long, in seconds, a lost interactor stays attached, how long a coalescing session waits for a step, and how
  -- long a committed resize waits for its client.
  read grace: number,
  read coalescing: number,
  read deadline: number,
}

export type Record = {
  control: Control,
  view: Session,
  owner: Owner,
  target: Target,
  -- What identifies the target: its surface where it has one.
  key: unknown,
  keys: { [unknown]: boolean },
  group: groupTarget.Group?,
  request: contracts.SessionRequest,
  live: boolean,
  ending: boolean,
  proposing: boolean,
  kind: contracts.InteractorKind?,
  start: TargetState,
  last: TargetState,
  -- The state whose bend a scale keeps: the start, or the state after the session last resized or bent the target.
  reference: TargetState,
  -- Where the edges that a size leaves in place lie, for a session that moves edges.
  anchor: contracts.Anchor?,
  touched: { [Component]: boolean },
  interactors: { Pointer },
  interactorView: { read [number]: Pointer },
  constraints: { Constraint },
  subspace: contracts.Subspace,
  effect: plugin.Effect?,
  keyRouting: boolean,
  coalesce: boolean,
  -- Seconds since the last proposal of a coalescing session, or since its owner let it go.
  idle: number,
  -- Whether the owner holds a coalescing session open, so its interval does not run.
  heldOpen: boolean,
  -- Seconds since each lost interactor last drove the session.
  lost: { [Pointer]: number },
}

-- A committed session that changed its target's content size while the client had not answered the request. Its drop
-- and its history entry wait for the answer or for the deadline. `records` tells a session whose change the
-- history records from one that applies a history entry.
export type Waiting = {
  read record: Record,
  read records: boolean,
  -- Run with the target's state once the commit publishes, for a history entry that expects the state it settles on.
  read settled: { (contracts.TargetState) -> () },
  elapsed: number,
}

export type State = {
  read host: Host,
  read context: plugin.Context,
  read records: { Record },
  -- The committed resizes that wait for their clients, oldest first.
  read waiting: { Waiting },
  read groups: { [Target]: groupTarget.Group },
  read byKey: { [unknown]: Record },
  read byView: { [Session]: Record },
  read stages: plugin.Ordered<contracts.Stage>,
  -- The session that holds key routing.
  routed: Record?,
  -- What `driven` last reported, so a change is reported once.
  reported: string,
}

local METHODS: { [contracts.InteractorKind]: bindings.Method } = {
  controller = 'controllers',
  hand = 'hands',
  mouse = 'keyboardMouse',
}

function state.new(host: Host): State
  return {
    host = host,
    context = host.context,
    records = {},
    waiting = {},
    groups = setmetatable({}, { __mode = 'k' }),
    byKey = {},
    byView = {},
    stages = plugin.ordered<<contracts.Stage>>(host.context),
    routed = nil,
    reported = '',
  }
end

-- Every target of one surface is identified by that surface, so two adapters of it share one session.
function state.keyOf(target: Target): unknown
  return target.surface or target
end

-- Reports the input methods that drive live sessions, and whether a session holds key routing, when either changed.
function state.report(current: State): ()
  local methods: { bindings.Method } = {}
  for _, record in current.records do
    local method: bindings.Method? = if record.kind
      then METHODS[record.kind]
      elseif record.keyRouting then 'keyboardMouse'
      else nil
    if record.live and method and not table.find(methods, method) then
      methods[#methods + 1] = method
    end
  end
  table.sort(methods)
  local routed = current.routed ~= nil
  local summary = table.concat(methods, ' ') .. (if routed then ' routed' else '')
  if summary ~= current.reported then
    current.reported = summary
    current.host.driven(methods, routed)
  end
end

return state
