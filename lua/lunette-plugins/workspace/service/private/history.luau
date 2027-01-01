-- Defines the history values recorded by workspace membership operations.

local history = require '@lunette-contracts/history'
local schema = require '@lunette-plugin/schema'
local state = require './state'

return history.kind<<state.Membership>> {
  name = 'workspace/membership',
  version = 1,
  schema = schema.object {
    workspace = schema.optional(schema.string { minLength = 1 }),
    pinned = schema.boolean(),
  },
}
