-- Runs one proposal through the session's own constraints, the registered stages, and the target's limits, in the
-- order the manipulation contract fixes, and applies the result. A constraint or stage that raises, or answers
-- something other than a state, is reported and skipped for that proposal, so one faulty plugin cannot stop every
-- mechanism.
local plugin = require '@lunette-plugin'
local contracts = require '@lunette-contracts/interaction'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local targetState = require './target-state'

local pipeline = {}

type Session = contracts.Session
type TargetState = contracts.TargetState

export type Run = {
  read session: Session,
  read target: contracts.Target,
  -- The state whose bend a scale keeps.
  read reference: TargetState,
  -- Where the edges that a size leaves in place lie, for a session that moves edges.
  read anchor: contracts.Anchor?,
  -- The components the session has applied, which the run extends.
  read touched: { [contracts.Component]: boolean },
  read kind: contracts.ProposalKind,
  read constraints: { read [number]: contracts.Constraint },
  read stages: { read [number]: plugin.OrderedEntry<contracts.Stage> },
  -- Whether the session is still live, which a callback can change.
  read live: () -> boolean,
}

-- `what` names the callback in a report of what it answered.
local function step(
  label: string,
  what: string,
  run: (Session, TargetState) -> TargetState,
  session: Session,
  state: TargetState
): TargetState
  local result = state
  protected.call(label, function(): ()
    result = targetState.checked(run(session, state), what)
  end)
  return result
end
local function constrain(run: Run, state: TargetState): TargetState
  for _, constraint in run.constraints do
    if not run.live() then
      break
    end
    state = step('interaction: session constraint', 'a session constraint', constraint.run, run.session, state)
  end
  return state
end

-- Answers the proposal with every applicable stage applied. A restore passes no stage, and an exact proposal passes no
-- assist. The session's own constraints run again after each assist, so an assist stays within them.
local function stages(run: Run, proposal: TargetState): TargetState
  if run.kind == 'restore' then
    return proposal
  end
  local state = constrain(run, proposal)
  for _, entry in run.stages do
    if not run.live() then
      break
    end
    local stage = entry.value
    if entry.active and (stage.kind == 'constraint' or run.kind == 'motion') then
      state = step('interaction: constraint stage', 'a constraint stage', stage.run, run.session, state)
      if stage.kind == 'assist' then
        state = constrain(run, state)
      end
    end
  end
  return state
end

-- The state with the curvature that keeps the target's bend at its scale. A resize or a change of density keeps the
-- radius instead, so a state with a content size takes none, and neither does one with a curvature of its own.
local function keepBend(run: Run, state: TargetState): TargetState
  local scale = state.scale
  if scale == nil or state.contentSize or state.curvature then
    return state
  end
  local bend = targetState.scaledBend(run.target, run.reference, scale, run.touched.curvature == true)
  return if bend then table.freeze { pose = state.pose, scale = scale, curvature = bend } else state
end

-- Applies the constrained proposal within the target's limits and answers the state the target took, or nil when the
-- session ended during the run. The second result is whether the proposal gave the target a content size or a curvature
-- of its own, so that a later scale keeps the bend it has then. The target's own errors reach the proposer.
function pipeline.propose(run: Run, proposal: TargetState): (TargetState?, boolean)
  local target = run.target
  local state = stages(run, proposal)
  if not run.live() then
    return nil, false
  end
  state = targetState.checked(target:limit(state), "a target's limit")
  if not run.live() then
    return nil, false
  end
  local shaped = state.contentSize ~= nil or state.curvature ~= nil
  state = keepBend(run, state)
  for _, component in targetState.COMPONENTS do
    if (state :: { [string]: unknown })[component] ~= nil then
      run.touched[component] = true
    end
  end
  -- The pose follows from the size that the target takes, which a client can commit long after this. A proposal with a
  -- pose of its own places the target itself.
  local sized = state.pose == nil and (state.scale ~= nil or state.contentSize ~= nil)
  local anchor = if sized then run.anchor else nil
  if anchor then
    run.touched.pose = true
  end
  target:apply(state, anchor)
  if not run.live() then
    return nil, false
  end
  return targetState.pick(targetState.checked(target:state(), "a target's state"), targetState.ALL), shaped
end

return pipeline
