-- Applies the workspace's own visibility effects without changing other owners' effects.

local plugin = require '@lunette-plugin'
local lunette = require '@lunette'
local state = require './state'

local visibility = {}

export type Record = {
  subject: string,
  key: string?,
  returns: boolean,
  window: lunette.Window?,
  value: state.Membership,
  -- The membership that the panel opened with.
  opened: state.Membership,
  hide: () -> plugin.Effect,
  alive: () -> boolean,
  hiding: plugin.Effect?,
}

function visibility.apply<K>(records: { read [K]: Record }, active: state.Id): ()
  for _, record in records do
    if record.alive() and not record.value.pinned and record.value.workspace ~= active and not record.hiding then
      local effect = record.hide()
      if record.alive() then
        record.hiding = effect
      else
        effect:dispose()
      end
    end
  end
  for _, record in records do
    local hiding = record.hiding
    if hiding and (record.value.pinned or record.value.workspace == active) then
      record.hiding = nil
      hiding:dispose()
    end
  end
end

return visibility
