-- Maps workspace identities to cells without adding spatial policy to workspace membership.

local plugin = require '@lunette-plugin'
local workspaces = require '@lunette-contracts/workspaces'

local grid = {}

-- A cell has integer coordinates: x to the right, y up, and z towards a user who looks at the grid from the front.
export type Listener = { read run: () -> () }
export type Service = {
  -- The cell of a workspace, or nil while the provider has not placed it.
  read cell: (Service, workspaces.Id) -> vector?,
  -- Returns nil for empty or invalid cells.
  read at: (Service, vector) -> workspaces.Id?,
  -- Moves an existing workspace to a free cell. Placing it at its current cell succeeds without a change.
  read place: (Service, workspaces.Id, vector) -> (boolean, string?),
  -- Reports cell assignments, moves, and removals after the mapping changes.
  read onChanged: (Service, plugin.Owner, Listener) -> plugin.Effect,
}

export type Capability = plugin.Capability<Service>
grid.capability = plugin.capability<<Service>> { name = 'lunette/workspace-grid', version = 1 }

-- Coordinates and differences between cells stay exact even with single-precision vectors.
grid.limit = 2 ^ 23 - 1

local function coordinate(value: number): boolean
  return math.abs(value) <= grid.limit and value % 1 == 0
end

function grid.isCell(value: unknown): boolean
  return type(value) == 'vector'
    and coordinate(value.x)
    and coordinate(value.y)
    and coordinate(value.z)
    -- A fourth component is no part of a cell, and would keep two equal cells from comparing equal.
    and (value :: any).w == 0
end

-- Why a workspace cannot be created in a cell, or nil when it can.
local function refusal(cells: Service, cell: vector): string?
  if not grid.isCell(cell) then
    return 'the cell must have three bounded integer coordinates'
  elseif cells:at(cell) then
    return 'the cell already holds a workspace'
  end
  return nil
end

-- Creates a workspace in a free cell and switches to it at once. Creates nothing when the cell is not free.
function grid.create(service: workspaces.Service, cells: Service, cell: vector): (workspaces.Workspace?, string?)
  local refused = refusal(cells, cell)
  if refused then
    return nil, refused
  end
  local workspace = service:create()
  cells:place(workspace.id, cell)
  return workspace, nil
end

-- Creates a workspace in a free cell for the panels, without switching to it.
function grid.assignToNew(
  service: workspaces.Service,
  cells: Service,
  cell: vector,
  panels: workspaces.PanelList
): (workspaces.Workspace?, string?)
  local refused = refusal(cells, cell)
  if refused then
    return nil, refused
  end
  local workspace, reason = service:assignToNew(panels)
  if workspace then
    cells:place(workspace.id, cell)
  end
  return workspace, reason
end

return grid
