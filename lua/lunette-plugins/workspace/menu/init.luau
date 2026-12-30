-- Registers the minimal workspace switcher in the wrist menu.
local plugin = require '@lunette-plugin'
local menu = require '@lunette-contracts/menu'
local workspaces = require '@lunette-contracts/workspaces'

type Row = { label: string, registration: menu.Registration }

return plugin.consumer<<{}, {}>> {
  name = 'desktop/workspace-menu',
  requires = { menu.capability, workspaces.capability },
  init = function(context: plugin.Context, _settings: {}): ()
    local menus = context:require(menu.capability)
    local service = context:require(workspaces.capability)
    local rows: { [workspaces.Id]: Row } = {}
    local function refresh(): ()
      local entries = service:list()
      local active = service:active().id
      local wanted: { [workspaces.Id]: boolean } = {}
      if #entries > 1 then
        for _, workspace in entries do
          wanted[workspace.id] = true
        end
      end
      for id, row in rows do
        if not wanted[id] then
          row.registration:dispose()
          rows[id] = nil
        end
      end
      for _, workspace in entries do
        local id = workspace.id
        if wanted[id] then
          local label = workspace.name or 'Unnamed workspace (' .. id .. ')'
          local row = rows[id]
          if row and row.label ~= label then
            row.registration:dispose()
            row = nil
          end
          if row then
            row.registration:update { selected = id == active }
          else
            rows[id] = {
              label = label,
              registration = menus:register(context, {
                id = 'desktop/workspace/' .. id,
                label = label,
                group = 'Workspaces',
                selected = id == active,
                run = function(): ()
                  service:activate(id)
                end,
              }),
            }
          end
        end
      end
    end
    service:onChanged(context, { run = refresh })
    refresh()
  end,
}
