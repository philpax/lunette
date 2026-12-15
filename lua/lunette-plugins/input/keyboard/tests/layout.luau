local testing = require '@testing'
local expect = testing.expect
local keys = require '@lunette-contracts/keys'
local keyboard = require '../'
local board = require '../private/board'
local layout = require '../private/layout'
local rows = require '../private/rows'

local test = testing.suite()
local codes = keys.CODES

local function placed(given: { layout.KeyRow }, code: number): layout.PlacedKey
  for _, key in layout.keysOf(given) do
    if key.source.code == code then
      return key
    end
  end
  error('no key ' .. code)
end

test('rows place spacers, offsets, and tall keys', function()
  local given: { layout.KeyRow } = {
    { { code = 30 }, { width = 0.5 }, { code = 31, x = 1 }, { code = 32, height = 2 } },
    { { code = 44, width = 2 }, { width = 1.5, height = 0.5 } },
    {},
    { { code = 45 } },
  }
  expect.equal(#layout.keysOf(given), 5, 'spacers are not keys')
  expect.equal(placed(given, 31).x, 2.5, 'a spacer and an offset leave room')
  expect.equal(placed(given, 32).height, 2, 'a tall key spans two rows')
  expect.equal(placed(given, 44).y, 1, 'a row advances by its shortest key')
  expect.equal(placed(given, 45).y, 2.5, 'a half-height spacer and an empty row advance by their heights')
  local width, height = layout.extentOf(given)
  expect.equal(width, 4.5, 'the width')
  expect.equal(height, 3.5, 'the height')
  expect.equal(#layout.keysOf {}, 0, 'no rows have no keys')
end)

test('every row of the default board is equally wide, in both layers', function()
  local default = rows.board(nil, nil)
  for name, given in { base = default.rows, fn = default.layers.fn } do
    for index, row in given do
      local width = layout.extentOf { row }
      expect.near(width, 16, 1e-9, `row {index} of {name}`)
    end
  end
  local columns, lines = board.extentOf(default)
  expect.equal(columns, 16, 'the layers share a width')
  expect.equal(lines, 5, 'and a height')
end)

test('the Fn layer puts the keys that do not fit over the base board without moving any', function()
  local default = rows.board(nil, nil)
  local function over(base: number, fn: number): ()
    local under, above = placed(default.rows :: any, base), placed(default.layers.fn :: any, fn)
    expect.equal(above.id, under.id, `{fn} takes the place of {base}`)
    expect.equal(above.width, under.width, 'at its width')
  end
  over(codes.escape, codes.grave)
  over(codes.digit1, codes.f1)
  over(codes.digit0, codes.f10)
  over(codes.minus, codes.f11)
  over(codes.equal, codes.f12)
  over(codes.delete, codes.insert)
  over(codes.left, codes.home)
  over(codes.q, codes.q)
  expect.equal(#layout.keysOf(default.layers.fn), #layout.keysOf(default.rows), 'both layers have the same keys')
end)

test('configured layers add to the default board, and configured rows replace it', function()
  local layer = { { { action = { kind = 'layer', layer = 'base' } } } }
  local added = rows.board(nil, { extra = layer :: any })
  expect.truthy(added.layers.fn and added.layers.extra, 'the Fn layer stays beside a configured one')
  local replaced = rows.board({ { { code = codes.y } } }, nil)
  expect.equal(next(replaced.layers), nil, 'configured rows bring no default layer')
end)

test('define refuses rows that the schema alone accepts', function()
  local function refused(config: any, message: string): ()
    expect.raises(function()
      keyboard.define(config)
    end, message)
  end
  refused({ rows = { { { code = 1, action = { kind = 'hide' } } } } }, 'has a code and an action')
  refused({ rows = { { { action = { kind = 'layer', layer = 'absent' } } } } }, 'names no layer: absent')
  refused({ layers = { base = {} } }, 'names a layer')
  refused({ keyUnit = 0.01, gap = 0.01 }, 'gap is smaller than keyUnit')
end)

return test
