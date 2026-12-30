local testing = require '@testing'
local file = require '@lunette-plugins/storage/versioned-file'
local workspaces = require '@lunette-contracts/workspaces'
local order = require '../private/order'
local expect = testing.expect
local test = testing.suite()

local FILE = 'workspace-order.saved'

local function listing(ordered: order.List): string
  local ids: { workspaces.Id } = {}
  for _, workspace in ordered.list() do
    table.insert(ids, workspace.id)
  end
  return table.concat(ids, ',')
end

test('saved order keeps surviving ids and appends new ids', function(): ()
  local native = testing.native()
  native.events.files[FILE] = file.render({ ids = { 'w2', 'gone', 'w1' } }, 1)
  local ordered = order.open()
  ordered.refresh { { id = 'w10' }, { id = 'w1' }, { id = 'w9' }, { id = 'w2' } }
  expect.equal(listing(ordered), 'w2,w1,w9,w10')
  expect.falsy(ordered.move('w2', -1), 'the first id cannot move up')
  expect.truthy(ordered.move('w1', -1))
  local reopened = order.open()
  reopened.refresh { { id = 'w2' }, { id = 'w1', name = 'Renamed' }, { id = 'w10' }, { id = 'w9' }, { id = 'w11' } }
  expect.equal(listing(reopened), 'w1,w2,w9,w10,w11')
  expect.equal(reopened.list()[1].name, 'Renamed', 'names come from the provider, not the order file')
end)

test('a newer order file is never overwritten', function(): ()
  local native = testing.native()
  local newer = file.render({ ids = { 'w2', 'w1' } }, 2)
  native.events.files[FILE] = newer
  local ordered = order.open()
  ordered.refresh { { id = 'w2' }, { id = 'w1' } }
  expect.equal(listing(ordered), 'w1,w2')
  expect.truthy(ordered.move('w2', -1))
  expect.equal(listing(ordered), 'w2,w1', 'in-memory reordering still works')
  expect.equal(native.events.files[FILE], newer)
end)

return test
