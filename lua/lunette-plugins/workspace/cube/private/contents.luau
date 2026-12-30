-- What the tiles hold: the workspace of each occupied cell with its name and its miniature. The switcher rebuilds this
-- when a workspace, a cell, or a panel changes and otherwise a few times a second, so a frame only draws it.
local grid = require '@lunette-contracts/workspace-grid'
local workspaces = require '@lunette-contracts/workspaces'
local miniature = require './miniature'

local contents = {}

export type Entry = {
  read id: workspaces.Id,
  -- The name, or nil for an unnamed workspace.
  read name: string?,
  read items: { miniature.Item },
  -- The panels that the tile has no room for.
  read omitted: number,
}

export type Contents = { [vector]: Entry }

contents.UNNAMED = 'Unnamed'
-- The most panels in one miniature. Beyond it, each is too small to recognise.
contents.MOST = 12

function contents.build(service: workspaces.Service, cells: grid.Service, box: vector): Contents
  local result: Contents = {}
  -- A switch keeps the pinned panels, so they are in every miniature. A hidden one stays hidden after a switch, whereas
  -- a hidden member can be hidden only because its workspace is inactive.
  local pinned: { workspaces.Panel } = {}
  for _, panel in service:pinned() do
    if not panel.hidden then
      table.insert(pinned, panel)
    end
  end
  for _, workspace in service:list() do
    local cell = cells:cell(workspace.id)
    if cell then
      local items, omitted = miniature.build(service:members(workspace.id), pinned, box, contents.MOST)
      result[cell] = { id = workspace.id, name = workspace.name, items = items, omitted = omitted }
    end
  end
  return result
end

return contents
