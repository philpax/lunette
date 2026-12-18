-- Provides owner-scoped keyboards, each a UI host panel built from the provider's rows and layers.
local config = require '@self/config'
local plugin = require '@lunette-plugin'
local focus = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local keyboard = require '@lunette-contracts/keyboard'
local uiComponents = require '@lunette-contracts/ui-components'
local uiHost = require '@lunette-contracts/ui-host'
local build = require '@self/private/service'

export type Config = config.Config
export type Arrangement = config.Arrangement
export type Keymap = config.Keymap
export type Settings = config.Settings
export type Key = keyboard.Key
export type KeyRow = keyboard.KeyRow

return plugin.provider {
  name = 'keyboard',
  capability = keyboard.capability,
  requires = { frame.capability, focus.capability, uiHost.capability, uiComponents.capability },
  schema = config.schema,
  build = build,
}
