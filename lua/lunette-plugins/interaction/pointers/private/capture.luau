-- Reports the end of host input capture, after which the mouse and the keyboard belong to the host desktop again.
-- docs/development/native/host-desktop.md#activation-and-release lists the releases. The native capture API reports
-- capture changes through `lunette.onInputCaptureChanged`; where the native layer does not provide it, nothing ends,
-- because the mouse and the keyboard then reach lunette only through the desktop window.
local lunette = require '@lunette'

local capture = {}

type Change = { read change: string }
type Subscribe = ((Change) -> ()) -> () -> ()

-- Answers the function that ends the subscription.
function capture.onEnded(callback: () -> ()): () -> ()
  -- The native capture API is not declared in every build of the native layer, so it is looked up by name.
  local subscribe = (lunette :: any).onInputCaptureChanged :: Subscribe?
  if type(subscribe) ~= 'function' then
    return function(): () end
  end
  return subscribe(function(event: Change): ()
    if event.change == 'ended' then
      callback()
    end
  end)
end

return capture
