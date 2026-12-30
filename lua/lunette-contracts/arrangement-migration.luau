-- Transfers legacy workspace tags without giving the workspace provider access to arrangement files.

local plugin = require '@lunette-plugin'
local panelProperties = require '@lunette-contracts/panel-properties'
local panels = require '@lunette-contracts/panels'

local migration = {}

export type LegacyEntry = {
  read kind: 'window' | 'monitor',
  -- The application id for a window or the monitor id for a mirror.
  read key: string,
  read slot: number,
  read tags: { string },
}

-- The callback receives all legacy entries, including absent panels and entries without tags. It returns true only
-- once the workspace store is durable. A retry can invoke it again with the same entries after an arrangement write
-- fails. The caller must reuse the committed migration and the original workspace tag names in that case.
export type Persist = ({ LegacyEntry }) -> (boolean, string?)

export type Service = {
  -- With no legacy file, succeeds without calling persist. An unreadable or newer file refuses the migration. On
  -- success with legacy data, the arrangement removes only workspaceTags and writes its new version atomically.
  read migrate: (Service, workspaceTags: { string }, persist: Persist) -> (boolean, string?),
  -- Uses the same 1-based slots as arrangement and panel properties. Returns nil for dead or unidentified panels.
  read panelId: (Service, panels.Panel) -> panelProperties.PanelId?,
}

export type Capability = plugin.Capability<Service>
migration.capability = plugin.capability<<Service>> { name = 'lunette/arrangement-migration', version = 1 }

return migration
