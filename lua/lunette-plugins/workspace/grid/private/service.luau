-- Reconciles the cell map with workspace lifecycle events and publishes cell changes.

local plugin = require '@lunette-plugin'
local grid = require '@lunette-contracts/workspace-grid'
local workspaces = require '@lunette-contracts/workspaces'
local listeners = require '@lunette-plugins/registration/listeners'
local config = require '../config'
local nearest = require './nearest'
local store = require './store'

local service = {}
type Service = grid.Service
type Id = workspaces.Id

function service.build(context: plugin.Context, settings: config.Settings): Service
  local workspacesService = context:require(workspaces.capability)
  local cells: store.Cells = {}
  local writable = false
  if settings.persist then
    cells, writable = store.open()
  end
  local occupied: nearest.Occupied = {}
  for id, cell in cells do
    occupied[cell] = id
  end
  local live: { [Id]: boolean } = {}
  -- The cell of the latest active workspace that had one. A workspace that was just created is active before it has a
  -- cell, so its place is chosen near the one that the user came from.
  local anchor = vector.pack(0, 0, 0)
  local changed = listeners.new<<() -> ()>>(context)

  local function publish(): ()
    if writable then
      store.save(cells)
    end
    changed:each('workspace grid: change listener', function(run: () -> ()): ()
      run()
    end)
  end

  local function reconcile(): ()
    local missing: { Id } = {}
    table.clear(live)
    for _, workspace in workspacesService:list() do
      local id = workspace.id
      live[id] = true
      if not cells[id] then
        table.insert(missing, id)
      end
    end
    local moved = false
    local kept: store.Cells = {}
    for id, cell in cells do
      if live[id] then
        kept[id] = cell
      else
        occupied[cell] = nil
        moved = true
      end
    end
    cells = kept
    anchor = cells[workspacesService:active().id] or anchor
    -- The workspace listing carries no ordering guarantee.
    table.sort(missing)
    for _, id in missing do
      local cell = nearest(occupied, anchor)
      if not cell then
        break
      end
      cells[id], occupied[cell] = cell, id
      moved = true
    end
    anchor = cells[workspacesService:active().id] or anchor
    if moved then
      publish()
    end
  end

  workspacesService:onChanged(context, { run = reconcile })
  reconcile()

  return {
    cell = function(_self: Service, id: Id): vector?
      return cells[id]
    end,
    at = function(_self: Service, cell: vector): Id?
      return if grid.isCell(cell) then occupied[cell] else nil
    end,
    place = function(_self: Service, id: Id, cell: vector): (boolean, string?)
      if not live[id] then
        return false, 'no workspace has id ' .. tostring(id)
      elseif not grid.isCell(cell) then
        return false, 'the cell must have three bounded integer coordinates'
      end
      local occupant = occupied[cell]
      if occupant == id then
        return true, nil
      elseif occupant then
        return false, 'the cell already holds a workspace'
      end
      local before = cells[id]
      if before then
        occupied[before] = nil
      end
      cells[id], occupied[cell] = cell, id
      if workspacesService:active().id == id then
        anchor = cell
      end
      publish()
      return true, nil
    end,
    onChanged = function(_self: Service, owner: plugin.Owner, listener: grid.Listener): plugin.Effect
      listeners.check('workspace grid onChanged', listener)
      return changed:add(owner, listener.run)
    end,
  }
end

return service
