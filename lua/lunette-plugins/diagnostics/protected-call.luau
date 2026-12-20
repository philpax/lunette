-- A protected call reports callback errors through lunette.reportError. Providers continue to later callbacks.

local lunette = require '@lunette'

local protected = {}

-- Calls run as `call` does, and answers the reported message as well when it raised.
function protected.attempt(context: string, run: () -> ()): (boolean, string?)
  local message: string? = nil
  local traceback = ''
  local ok = xpcall(run, function(raised: unknown)
    message = tostring(raised)
    traceback = debug.traceback('', 2)
  end)
  if ok then
    return true, nil
  end
  local reported = message or 'the callback raised nothing describable'
  lunette.reportError {
    context = context,
    message = reported,
    traceback = traceback,
  }
  return false, reported
end

-- Calls run, answering whether it returned; when it raised, its error is reported under context.
function protected.call(context: string, run: () -> ()): boolean
  return (protected.attempt(context, run))
end

return protected
