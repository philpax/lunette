-- Publishes a spatial arrangement for consumers that use workspace cells.

local plugin = require '@lunette-plugin'
local grid = require '@lunette-contracts/workspace-grid'
local workspaces = require '@lunette-contracts/workspaces'
local config = require '@self/config'
local service = require '@self/private/service'

export type Config = config.Config
export type Settings = config.Settings

local function define(): plugin.Definition<Config>
  return plugin.provider<<Config, Settings, grid.Service>>({
    name = 'desktop/workspace-grid',
    capability = grid.capability,
    requires = { workspaces.capability },
    schema = config.schema,
    build = service.build,
  }).definition
end

return { definition = define }
