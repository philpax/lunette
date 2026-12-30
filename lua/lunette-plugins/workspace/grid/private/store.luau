-- Reads and atomically saves the grid independently of the workspace store.

local grid = require '@lunette-contracts/workspace-grid'
local workspaces = require '@lunette-contracts/workspaces'
local versionedFile = require '@lunette-plugins/storage/versioned-file'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'

export type Cells = { [workspaces.Id]: vector }
type Row = { id: workspaces.Id, x: number, y: number, z: number }

local store = {}
local FILE = 'workspace-grid.saved'
local VERSION = 1

local function decode(data: { [string]: any }): Cells
  for key in data do
    assert(key == 'cells', 'unknown field ' .. tostring(key))
  end
  assert(type(data.cells) == 'table', 'the file has no cell list')
  local cells: Cells = {}
  local seen: { [vector]: boolean } = {}
  local count = 0
  for index, row in data.cells do
    count += 1
    assert(
      type(index) == 'number' and index >= 1 and index <= #data.cells and index % 1 == 0,
      'invalid cell list index'
    )
    assert(type(row) == 'table', 'a cell is not a record')
    for key in row do
      assert(key == 'id' or key == 'x' or key == 'y' or key == 'z', 'unknown cell field ' .. tostring(key))
    end
    local id, x, y, z = row.id, row.x, row.y, row.z
    assert(type(id) == 'string' and not cells[id], 'invalid or repeated workspace id')
    assert(type(x) == 'number' and type(y) == 'number' and type(z) == 'number', 'a cell has no numeric coordinates')
    local cell = vector.pack(x, y, z)
    assert(grid.isCell(cell) and cell.x == x and cell.y == y and cell.z == z, 'invalid cell coordinates')
    assert(not seen[cell], 'repeated cell coordinates')
    cells[id], seen[cell] = cell, true
  end
  assert(count == #data.cells, 'the cell list has gaps')
  return cells
end

function store.open(): (Cells, boolean)
  local function load(): Cells
    -- Read the actual save path so a file from a mounted source cannot stand in for the save file.
    local path = lovr.filesystem.getSaveDirectory() .. '/' .. FILE
    local text, reason = lovr.filesystem.read(path)
    if not text then
      if reason and reason ~= 'Not found' then
        error(reason, 0)
      end
      return {}
    end
    local loaded = versionedFile.parse(text, FILE, VERSION)
    if loaded.kind == 'data' then
      return decode(loaded.data)
    elseif loaded.kind == 'fromTheFuture' then
      error(`version {loaded.found} is newer than version {VERSION}`, 0)
    elseif loaded.kind == 'broken' then
      error(loaded.message, 0)
    end
    return {}
  end
  local ok, cells = pcall(load)
  if not ok then
    logging.report(`{FILE} is left alone: {tostring(cells)}`, 'warn')
    return {}, false
  end
  return cells, true
end

function store.save(cells: Cells): ()
  local rows: { Row } = {}
  for id, cell in cells do
    table.insert(rows, { id = id, x = cell.x, y = cell.y, z = cell.z })
  end
  table.sort(rows, function(a: Row, b: Row): boolean
    return a.id < b.id
  end)
  local ok, failure = pcall(versionedFile.write, FILE, VERSION, { cells = rows })
  if not ok then
    logging.report(`{FILE} could not be written: {tostring(failure)}`, 'warn')
  end
end

return store
