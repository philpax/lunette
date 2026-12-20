-- The native bindings: the capture toggle, which every context reserves, and the safe mode bindings, which safe mode
-- reserves. The native layer recognises them before Lua dispatch and reports them under the pseudo-entry ids
-- `native/capture` and `native/safe-mode`. docs/development/native/host-desktop.md#activation-and-release owns the
-- capture toggle.

local contract = require '@lunette-contracts/bindings'

local native = {}

export type Binding = {
  read entry: 'native/capture' | 'native/safe-mode',
  read name: string,
  read description: string,
  read availability: contract.Availability?,
  read keyboardMouse: contract.Inputs?,
  read controllers: contract.Inputs?,
  read hands: contract.Inputs?,
  read reserved: contract.Reservation,
}

-- The native API does not report its bindings yet, so there are none to reserve or list. When it does, this reads
-- them, and the bindings service reserves and lists them with no other change.
function native.bindings(): { Binding }
  return {}
end

return native
