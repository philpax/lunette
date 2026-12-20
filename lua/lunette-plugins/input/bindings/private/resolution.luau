-- Decides which registrations hold their inputs, which active registration shadows another, and which registration a
-- key press or a mouse gesture matches. Every decision is a pure function of the registrations in desktop composition
-- order and the reserved inputs, so registration time never decides which binding wins.

local lunette = require '@lunette'
local contract = require '@lunette-contracts/bindings'
local identity = require './identity'

local resolution = {}

export type Candidate = {
  read id: string,
  read entry: string,
  read context: contract.Context,
  read availability: contract.Availability?,
  read methods: { [contract.Method]: identity.Method },
  -- The broker executes the candidate's key chords.
  read broker: boolean,
  read recovery: boolean,
}

export type Reserved = {
  read id: string,
  read where: contract.Reservation,
  read method: contract.Method,
  read input: identity.Normal,
}

-- The rank of each context, where a lower rank is more specific.
local RANK: { [string]: number } = {}
for index, description in contract.CONTEXTS do
  RANK[description.name] = index
end
resolution.RANK = table.freeze(RANK)

-- A simulator binding exists beside every binding without an availability, and a safe mode binding likewise, but a
-- simulator binding and a safe mode binding never exist together.
local function coexist(first: contract.Availability?, second: contract.Availability?): boolean
  return first == nil or second == nil or first == second
end

local function overlapping(first: identity.Method?, second: identity.Method?): boolean
  if first == nil or second == nil then
    return false
  end
  for _, a in first.inputs do
    for _, b in second.inputs do
      if identity.overlaps(a, b) then
        return true
      end
    end
  end
  return false
end

local function shadows(first: identity.Method?, second: identity.Method?): boolean
  if first == nil or second == nil then
    return false
  end
  for _, a in first.inputs do
    for _, b in second.inputs do
      if identity.shadows(a, b) then
        return true
      end
    end
  end
  return false
end

-- Whether two candidates share an input of some method.
local function conflict(first: Candidate, second: Candidate): boolean
  for _, method in contract.METHODS do
    if overlapping(first.methods[method], second.methods[method]) then
      return true
    end
  end
  return false
end

-- Whether a reservation covers a candidate's context and availability.
local function covers(reserved: Reserved, candidate: Candidate): boolean
  if reserved.where == 'every-context' then
    return true
  elseif reserved.where == 'safe-mode' then
    return candidate.availability == 'safe-mode'
  end
  return candidate.context == reserved.where
end

-- The reservation that each of a recovery candidate's inputs equals, or nil when an input has none.
local function claimed(candidate: Candidate, reserved: { read [number]: Reserved }): { [Reserved]: boolean }?
  local result: { [Reserved]: boolean } = {}
  for _, method in contract.METHODS do
    local inputs = candidate.methods[method]
    if inputs then
      for _, input in inputs.inputs do
        local found: Reserved? = nil
        for _, reservation in reserved do
          if reservation.method == method and identity.equal(reservation.input, input) then
            found = reservation
            break
          end
        end
        if not found then
          return nil
        end
        result[found] = true
      end
    end
  end
  return result
end

local function refusedBy(candidate: Candidate, winner: Candidate): string
  local source = if winner.entry == candidate.entry
    then 'which the same entry registered first'
    else 'which an earlier entry in desktop composition registered'
  return `it conflicts with {winner.id}, {source}`
end

-- Answers, for each candidate in order, the reason it is refused, or false for an accepted candidate.
function resolution.resolve(
  candidates: { read [number]: Candidate },
  reserved: { read [number]: Reserved }
): { string | false }
  local outcomes: { string | false } = {}
  local accepted: { Candidate } = {}
  for index, candidate in candidates do
    local reason: string? = nil
    local claims: { [Reserved]: boolean }? = nil
    if candidate.recovery then
      claims = claimed(candidate, reserved)
      if not claims then
        reason = 'it claims a recovery input that no reservation holds'
      end
    end
    if not reason then
      for _, reservation in reserved do
        if
          not (claims and claims[reservation])
          and covers(reservation, candidate)
          and overlapping(candidate.methods[reservation.method], {
            label = '',
            inputs = { reservation.input },
          })
        then
          reason = `its input overlaps the reserved input of {reservation.id}`
          break
        end
      end
    end
    if not reason and candidate.context == 'mirror-passthrough' then
      for _, other in accepted do
        if other.context == 'mirror-passthrough' then
          reason = `mirror passthrough holds only the binding that ends it, {other.id}`
          break
        end
      end
    end
    if not reason then
      for _, other in accepted do
        if
          other.context == candidate.context
          and coexist(other.availability, candidate.availability)
          and conflict(other, candidate)
        then
          reason = refusedBy(candidate, other)
          break
        end
      end
    end
    if reason then
      outcomes[index] = reason
    else
      outcomes[index] = false
      accepted[#accepted + 1] = candidate
    end
  end
  return outcomes
end

-- What the broker reads about the contexts and the session now.
export type State = {
  -- Whether a context is active for an input method.
  read active: (contract.Context, contract.Method) -> boolean,
  -- Whether a binding with this availability exists now.
  read available: (contract.Availability?) -> boolean,
}

local function live(candidate: Candidate, outcome: string | false, state: State, method: contract.Method): boolean
  return outcome == false and state.active(candidate.context, method) and state.available(candidate.availability)
end

-- Whether the candidate's inputs of the method are live now: it is accepted, available, and its context is active for
-- the method.
function resolution.live(
  candidates: { read [number]: Candidate },
  outcomes: { read [number]: string | false },
  index: number,
  method: contract.Method,
  state: State
): boolean
  return live(candidates[index], outcomes[index], state, method)
end

-- Whether an accepted binding of a more specific context active for the method shadows the candidate's inputs of the
-- method. A shadowing binding names the same control on the same hand with the same modifiers and surface classes,
-- whatever its gesture, while conflicts and reservations compare gestures too. During mirror passthrough, the
-- context's own binding shadows every other mouse and keyboard binding. An entry's own bindings never shadow each
-- other, because its mechanism already decides between them, as direct grab tells a second hand's grip on the held
-- panel from a grip that starts another grab.
function resolution.shadowed(
  candidates: { read [number]: Candidate },
  outcomes: { read [number]: string | false },
  index: number,
  method: contract.Method,
  state: State
): boolean
  local candidate = candidates[index]
  local rank = RANK[candidate.context]
  if
    method == 'keyboardMouse'
    and candidate.context ~= 'mirror-passthrough'
    and state.active('mirror-passthrough', 'keyboardMouse')
  then
    return true
  end
  local inputs = candidate.methods[method]
  for other, outcome in outcomes do
    local shadowing = candidates[other]
    if
      other ~= index
      and shadowing.entry ~= candidate.entry
      and RANK[shadowing.context] < rank
      and live(shadowing, outcome, state, method)
      and coexist(shadowing.availability, candidate.availability)
      and shadows(shadowing.methods[method], inputs)
    then
      return true
    end
  end
  return false
end

-- The candidate that a key press with these chord modifiers matches in the most specific active context, or nil.
function resolution.matchKey(
  candidates: { read [number]: Candidate },
  outcomes: { read [number]: string | false },
  key: KeyCode,
  chord: string,
  state: State
): number?
  local best: number? = nil
  for index, candidate in candidates do
    local inputs = candidate.methods.keyboardMouse
    if inputs and live(candidate, outcomes[index], state, 'keyboardMouse') then
      for _, input in inputs.inputs do
        if
          input.kind == 'key'
          and input.chord == chord
          and identity.has(input.gestures, 'tap' :: contract.Gesture)
          and table.find(input.controls, key)
        then
          if best == nil or RANK[candidate.context] < RANK[candidates[best].context] then
            best = index
          end
          break
        end
      end
    end
  end
  return best
end

local function subset(held: { [lunette.ModifierName]: boolean }, modifiers: { lunette.ModifierName }): boolean
  for name in held do
    if not table.find(modifiers, name) then
      return false
    end
  end
  return true
end

-- Whether a bound chord that the broker executes, or a bound mouse gesture, could still match while these chord
-- modifiers are held: some live binding's modifiers include all of them.
function resolution.couldMatch(
  candidates: { read [number]: Candidate },
  outcomes: { read [number]: string | false },
  held: { [lunette.ModifierName]: boolean },
  state: State
): boolean
  for index, candidate in candidates do
    local inputs = candidate.methods.keyboardMouse
    if inputs and live(candidate, outcomes[index], state, 'keyboardMouse') then
      for _, input in inputs.inputs do
        local eligible = input.kind == 'mouse'
          or (candidate.broker and identity.has(input.gestures, 'tap' :: contract.Gesture))
        if eligible and #input.modifiers > 0 and subset(held, input.modifiers) then
          return true
        end
      end
    end
  end
  return false
end

-- Whether a live mouse binding takes this control with exactly these chord modifiers, which is then a lunette gesture.
function resolution.matchMouse(
  candidates: { read [number]: Candidate },
  outcomes: { read [number]: string | false },
  control: contract.MouseControl,
  chord: string,
  state: State
): boolean
  if chord == '' then
    return false
  end
  for index, candidate in candidates do
    local inputs = candidate.methods.keyboardMouse
    if inputs and live(candidate, outcomes[index], state, 'keyboardMouse') then
      for _, input in inputs.inputs do
        if input.kind == 'mouse' and input.chord == chord and table.find(input.controls, control) then
          return true
        end
      end
    end
  end
  return false
end

return resolution
