-- A protected call reports callback errors through lunette.reportError. Providers continue to later callbacks.

local lunette = require '@lunette'

local protected = {}

type Failure = { read message: string, read traceback: string }

-- One handler for every call, because each frame makes dozens of protected calls and few raise.
local function describe(raised: unknown): Failure
  return { message = tostring(raised), traceback = debug.traceback('', 2) }
end

-- Calls run as `call` does, and answers the reported message as well when it raised.
function protected.attempt<A...>(context: string, run: (A...) -> (), ...: A...): (boolean, string?)
  local ok, raised = (xpcall :: any)(run, describe, ...)
  if ok then
    return true, nil
  end
  -- An error inside the handler, such as from a value whose string conversion raises, leaves no description.
  local failure: Failure = if type(raised) == 'table' and type(raised.message) == 'string'
    then raised
    else { message = 'the callback raised nothing describable', traceback = '' }
  lunette.reportError {
    context = context,
    message = failure.message,
    traceback = failure.traceback,
  }
  return false, failure.message
end

-- Calls run with the values that follow it, answering whether it returned; when it raised, its error is reported under
-- context.
function protected.call<A...>(context: string, run: (A...) -> (), ...: A...): boolean
  return (protected.attempt(context, run, ...))
end

return protected
