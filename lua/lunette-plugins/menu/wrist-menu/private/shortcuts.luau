-- Shortcut action ids that a later version renamed. A shortcut under an earlier id shows the renamed action, and the
-- saved settings that name it are rewritten once; a configuration from `main.luau` is mapped when read and never
-- saved.

local shortcuts = {}

local RENAMED: { [string]: string } = {
  ['desktop/playspace/recenter'] = 'workspace-frame/recenter',
}

-- The shortcuts under their current ids, and whether any was renamed.
function shortcuts.current(ids: { read [number]: unknown }): ({ unknown }, boolean)
  local result: { unknown } = {}
  local renamed = false
  for index, id in ids do
    local current = if type(id) == 'string' then RENAMED[id] else nil
    renamed = renamed or current ~= nil
    result[index] = current or id
  end
  return result, renamed
end

-- Rewrites saved shortcuts under their current ids, or answers nil when none was renamed.
function shortcuts.migrateSaved(saved: { [string]: unknown }): { [string]: unknown }?
  local ids = saved.shortcuts
  if type(ids) ~= 'table' then
    return nil
  end
  local current, renamed = shortcuts.current(ids :: { unknown })
  if not renamed then
    return nil
  end
  saved.shortcuts = current
  return saved
end

return shortcuts
