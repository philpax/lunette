-- Translates legacy arrangement entries using the initial workspace names and ids.

local migration = require '@lunette-contracts/arrangement-migration'
local properties = require '@lunette-contracts/panel-properties'
local state = require './state'

local migrate = {}

function migrate.import(current: state.State, entries: { migration.LegacyEntry }, names: { read [number]: string }): ()
  for _, entry in entries do
    local first: number? = if entry.kind == 'monitor' and #entry.tags == 0 then 1 else nil
    for index, name in names do
      if table.find(entry.tags, name) then
        first = index
        break
      end
    end
    if first then
      local id = 'w' .. first
      local identity: properties.PanelId = if entry.kind == 'window'
        then { kind = 'window', appId = entry.key, slot = entry.slot }
        else { kind = 'monitor', key = entry.key, slot = entry.slot }
      local key = properties.encodeId(identity)
      if not current.panels[key] then
        current.panels[key] = {
          value = state.resolve(current, state.member(id)),
          returns = entry.kind == 'monitor',
          legacy = if entry.kind == 'window' then true else nil,
        }
      end
    end
  end
end

return migrate
