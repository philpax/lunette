-- Covers how the grid gives cells to workspaces, keeps them across sessions, and refuses what it cannot keep.
local testing = require '@testing'
local contract = require '@lunette-contracts/workspace-grid'
local file = require '@lunette-plugins/storage/versioned-file'
local workspaces = require '@lunette-contracts/workspaces'
local nearest = require '../private/nearest'
local entry = require '../'
local expect = testing.expect
local test = testing.suite()

local FILE = 'workspace-grid.saved'

local function start(
  native: testing.Native,
  names: { string },
  config: entry.Config?
): (testing.Session, workspaces.Service, contract.Service)
  local session = testing.boot({
    'frame',
    'theme',
    'panels',
    {
      id = 'desktop/workspaces',
      definition = require('@lunette-plugins/workspace/service').definition,
      config = { names = names },
    },
    { id = 'desktop/workspace-grid', definition = entry.definition, config = config },
  }, { native = native })
  return session,
    assert(session:observe(workspaces.capability).service),
    assert(session:observe(contract.capability).service)
end

local function named(ws: workspaces.Service, name: string): workspaces.Id
  for _, workspace in ws:list() do
    if workspace.name == name then
      return workspace.id
    end
  end
  error('missing workspace ' .. name)
end

test('the nearest free cell is by distance and then in a fixed order around the origin', function(): ()
  local origin = vector.pack(5, -2, 3)
  local occupied: { [vector]: string } = {}
  local order = {
    vector.pack(0, 0, 0),
    vector.pack(1, 0, 0),
    vector.pack(-1, 0, 0),
    vector.pack(0, 1, 0),
    vector.pack(0, -1, 0),
    vector.pack(0, 0, 1),
    vector.pack(0, 0, -1),
    vector.pack(1, 1, 0),
  }
  for index, offset in order do
    local cell = assert(nearest(occupied, origin))
    expect.equal(cell, origin + offset, `cell {index}`)
    occupied[cell] = tostring(index)
  end
  -- No occupied set leaves a nearer free cell than the one chosen.
  for index = #order + 1, 60 do
    local cell = assert(nearest(occupied, origin))
    local distance = vector.magnitude(cell - origin)
    for x = -4, 4 do
      for y = -4, 4 do
        for z = -4, 4 do
          local other = origin + vector.pack(x, y, z)
          expect.truthy(
            occupied[other] or vector.magnitude(other - origin) >= distance - 1e-6,
            'a nearer cell was free'
          )
        end
      end
    end
    occupied[cell] = tostring(index)
  end
  expect.equal(
    nearest({ [vector.pack(contract.limit, 0, 0)] = 'edge' }, vector.pack(contract.limit, 0, 0)),
    vector.pack(contract.limit - 1, 0, 0),
    'a cell beyond the limit is never chosen'
  )
end)

test('a new workspace takes the free cell nearest the one the user came from', function(): ()
  local session, ws, grid = start(testing.native(), { 'Main', 'Web' })
  local main, web = named(ws, 'Main'), named(ws, 'Web')
  expect.equal(grid:cell(main), vector.pack(0, 0, 0), 'the first workspace has the origin')
  expect.equal(grid:cell(web), vector.pack(1, 0, 0), 'the next is beside it')
  expect.equal(grid:at(vector.pack(1, 0, 0)), web)
  assert(grid:place(web, vector.pack(10, 0, 0)))
  ws:activate(web)
  local made = ws:create()
  expect.equal(grid:cell(made.id), vector.pack(11, 0, 0), 'a new one is beside the workspace that was active')
  ws:rename(made.id, 'Made')
  ws:activate(main)
  expect.equal(grid:cell(ws:create().id), vector.pack(1, 0, 0))
  session:close()
end)

test('a workspace that ends gives up its cell and listeners hear each change once', function(): ()
  local session, ws, grid = start(testing.native(), { 'Main', 'Web' })
  local heard = 0
  grid:onChanged(assert(session:observe(contract.capability).context), {
    run = function(): ()
      heard += 1
    end,
  })
  local web = named(ws, 'Web')
  local cell = assert(grid:cell(web))
  ws:delete(web)
  expect.equal(heard, 1, 'a removal is one change')
  expect.equal(grid:cell(web), nil)
  expect.equal(grid:at(cell), nil, 'the cell is free')
  ws:rename(named(ws, 'Main'), 'Home')
  expect.equal(heard, 1, 'a new name moves nothing')
  session:close()
end)

test('a cell holds one workspace and only a valid cell is taken', function(): ()
  local session, ws, grid = start(testing.native(), { 'Main', 'Web' })
  local main, web = named(ws, 'Main'), named(ws, 'Web')
  local function refused(id: string, cell: any, why: string): ()
    local ok, reason = grid:place(id, cell)
    expect.truthy(not ok and reason, why)
  end
  refused(web, vector.pack(0, 0, 0), 'an occupied cell')
  refused('missing', vector.pack(4, 0, 0), 'an unknown workspace')
  refused(web, vector.pack(0.5, 0, 0), 'a fraction')
  refused(web, vector.pack(math.huge, 0, 0), 'an infinite coordinate')
  refused(web, vector.pack(0 / 0, 0, 0), 'no number')
  refused(web, 'cell', 'no vector')
  expect.equal(grid:at(vector.pack(0.5, 0, 0)), nil)
  expect.equal(grid:cell(web), vector.pack(1, 0, 0), 'a refusal changes nothing')
  expect.truthy(grid:place(main, vector.pack(0, 0, 0)), 'the same cell succeeds')
  local none, reason = contract.create(ws, grid, vector.pack(1, 0, 0))
  expect.truthy(none == nil and reason, 'no workspace is created in an occupied cell')
  expect.equal(#ws:list(), 2)
  local made = assert(contract.create(ws, grid, vector.pack(-3, 2, 7)))
  expect.equal(grid:cell(made.id), vector.pack(-3, 2, 7), 'one is created in a free cell')
  expect.equal(ws:active().id, made.id, 'and is active')
  session:close()
end)

test('cells return in the next session and stale ones do not', function(): ()
  local native = testing.native()
  local session, ws, grid = start(native, { 'Main', 'Web' })
  assert(grid:place(named(ws, 'Web'), vector.pack(-4, 3, 2)))
  session:close()
  local saved = assert(native.events.files[FILE], 'the grid has its own file')
  expect.truthy(string.find(saved, 'version = 1', 1, true))
  local kept = native.events.files
  local again = testing.native()
  for name, text in kept do
    again.events.files[name] = text
  end
  local second, secondWs, secondGrid = start(again, { 'Main', 'Web' })
  expect.equal(secondGrid:cell(named(secondWs, 'Web')), vector.pack(-4, 3, 2), 'the cell returns')
  second:close()
  local third = testing.native()
  third.events.files[FILE] = file.render({ cells = { { id = 'gone', x = 0, y = 0, z = 0 } } }, 1)
  local last, lastWs, lastGrid = start(third, { 'Main' })
  expect.equal(lastGrid:cell 'gone', nil, 'a workspace that no longer exists has no cell')
  expect.equal(lastGrid:cell(lastWs:active().id), vector.pack(0, 0, 0), 'and leaves its cell free')
  last:close()
end)

test('a newer or damaged file is left alone, and the grid still works', function(): ()
  local broken = {
    newer = file.render({ cells = {} }, 2),
    ['not Lua'] = 'return {',
    ['a repeated cell'] = file.render({
      cells = { { id = 'w1', x = 0, y = 0, z = 0 }, { id = 'w2', x = 0, y = 0, z = 0 } },
    }, 1),
    ['a fraction'] = file.render({ cells = { { id = 'w1', x = 0.5, y = 0, z = 0 } } }, 1),
    ['an unknown field'] = file.render({ cells = {}, colours = {} }, 1),
  }
  for what, text in broken do
    local native = testing.native()
    native.events.files[FILE] = text
    local session, ws, grid = start(native, { 'Main', 'Web' })
    assert(grid:place(named(ws, 'Web'), vector.pack(0, 5, 0)))
    expect.equal(grid:cell(named(ws, 'Web')), vector.pack(0, 5, 0), `{what} leaves a working grid`)
    session:close()
    expect.equal(native.events.files[FILE], text, `{what} is not overwritten`)
  end
end)

test('without persistence the grid writes nothing', function(): ()
  local native = testing.native()
  local session = start(native, { 'Main', 'Web' }, { persist = false })
  session:close()
  expect.equal(native.events.files[FILE], nil)
end)

return test
