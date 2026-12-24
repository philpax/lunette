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

-- Applies the constrained proposal within the target's limits and answers the state the target took, or nil when the
-- session ended during the run. The target's own errors reach the proposer.
function pipeline.propose(run: Run, proposal: TargetState): TargetState?
  local target = run.target
  local state = stages(run, proposal)
  if not run.live() then
    return nil
  end
  state = targetState.checked(target:limit(state), "a target's limit")
  if not run.live() then
    return nil
  end
  for _, component in targetState.COMPONENTS do
    if (state :: { [string]: unknown })[component] ~= nil then
      run.touched[component] = true
    end
  end
  target:apply(state)
  if not run.live() then
    return nil
  end
  return targetState.pick(targetState.checked(target:state(), "a target's state"), targetState.ALL)
end

return pipeline
