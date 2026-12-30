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

-- The callback receives the original entries, including absent panels and entries without tags. Ordinary saves do
-- not change the legacy entries, and tags saved during the wait do not take part in migration. The callback returns
-- true only once the workspace store is durable. If the arrangement write fails, a retry can invoke it again with
-- the same legacy identities and tags. The caller must reuse the committed migration and workspace tag names.
export type Persist = ({ LegacyEntry }) -> (boolean, string?)

export type Service = {
  -- With no pending migration, succeeds without calling persist. An unreadable or newer file refuses migration.
  -- On success with legacy data, the arrangement removes workspaceTags from the legacy tags and writes atomically.
  read migrate: (Service, workspaceTags: { string }, persist: Persist) -> (boolean, string?),
  -- Uses the same 1-based slots as arrangement and panel properties. Returns nil for dead or unidentified panels.
  read panelId: (Service, panels.Panel) -> panelProperties.PanelId?,
}

export type Capability = plugin.Capability<Service>
migration.capability = plugin.capability<<Service>> { name = 'lunette/arrangement-migration', version = 1 }

return migration
