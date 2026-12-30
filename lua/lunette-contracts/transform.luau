-- The outlet of the Transform section in a panel's Settings popup, which other plugins contribute controls to through
-- the UI host without importing the section's owner. The section's owner places the outlet once in the section. The
-- gizmo contributes its hide and frame-axes toggles there.

local schema = require '@lunette-plugin/schema'
local uiHost = require '@lunette-contracts/ui-host'

local transform = {}

-- The controls apply to every panel, so a contribution receives no props.
transform.controls = uiHost.outlet {
  name = 'lunette/transform/controls',
  version = { major = 1, minor = 0 },
  props = schema.object {},
}

return transform
