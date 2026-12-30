-- The panel's two status lines: whether lunette has the mouse and keyboard, and what the keys go to.

local lunette = require '@lunette'
local bindings = require '@lunette-contracts/bindings'

local status = {}

type Waiting = index<lunette.InputCaptureStatus, 'waiting'>

local WAITING: { [string]: string } = {
  opening = 'Capture is starting',
  held = 'Capture starts once every key and button is released',
  barrier = 'Move the host pointer past the right screen edge to start capture',
}

-- `chord` is the input that ends capture, and starts it too while lunette listens, or nil when no binding names it.
function status.capture(state: lunette.InputCaptureStatus, chord: string?): string
  if state.state == 'active' then
    return if chord then `Captured: {chord} gives them back to the host` else 'Captured: the Capture button ends it'
  elseif state.state == 'pending' then
    return WAITING[(state.waiting :: Waiting) or 'opening'] or WAITING.opening
  end
  return if chord and state.listening
    then `Not captured: {chord} or the Capture button starts it`
    else 'Not captured: the Capture button starts it'
end

-- What holds keyboard focus: a window with its name, the host desktop, or one of lunette's own panels.
export type Holder =
  { read kind: 'window', read name: string? }
  | { read kind: 'host' }
  | { read kind: 'panel' }
  | { read kind: 'none' }

-- `routed` is whether a manipulation holds key routing, and so takes every key whatever holds focus.
function status.keys(routed: boolean, claim: bindings.Claim?, holder: Holder): string
  if routed or claim == 'lunette' then
    return 'Keys go to lunette'
  elseif claim == 'host' or holder.kind == 'host' then
    return 'Keys go to the host desktop'
  elseif holder.kind == 'window' then
    return `Keys go to {holder.name or 'a window'}`
  elseif holder.kind == 'panel' then
    return 'Keys go to a lunette panel'
  end
  return 'Keys go nowhere: point the mouse at a window'
end

return status
