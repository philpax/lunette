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

local function arrangement(name: string): rows.Board
  for _, given in rows.defaults() do
    if given.name == name then
      return given
    end
  end
  error('no arrangement ' .. name)
end

test('the default arrangements are the 65% board, a full-size board, and a symbols pad, in that order', function()
  local names = {}
  for index, given in rows.defaults() do
    names[index] = given.name
  end
  expect.equal(table.concat(names, ', '), '65%, Full size, Symbols')
  expect.equal(rows.arrangements(nil)[1].name, '65%', 'a configuration without arrangements has the defaults')
end)

test('every row of the 65% board is equally wide, in both layers', function()
  local compact = arrangement '65%'
  for name, given in { base = compact.rows, fn = compact.layers.fn } do
    for index, row in given do
      local width = layout.extentOf { row }
      expect.near(width, 16, 1e-9, `row {index} of {name}`)
    end
  end
  local columns, lines = board.extentOf(compact)
  expect.equal(columns, 16, 'the layers share a width')
  expect.equal(lines, 5, 'and a height')
end)

test('the full-size board lines up its clusters in columns', function()
  local full = arrangement('Full size').rows :: { layout.KeyRow }
  local function column(name: string, ...: number): ()
    local x = placed(full, (select(1, ...)))
    for index = 2, select('#', ...) do
      expect.near(placed(full, (select(index, ...))).x, x.x, 1e-9, `the {name} column`)
    end
  end
  column('navigation', codes.insert, codes.delete, codes.left, codes.sysRq)
  column('arrow', codes.home, codes['end'], codes.up, codes.down)
  column('number pad', codes.numLock, codes.keypad7, codes.keypad4, codes.keypad1, codes.keypad0)
  column('operator', codes.keypadMinus, codes.keypadPlus, codes.keypadEnter)
  expect.equal(placed(full, codes.keypadPlus).height, 2, 'plus spans two rows')
  expect.equal(placed(full, codes.keypadEnter).height, 2, 'and so does enter')
  expect.near(placed(full, codes.f12).x + 1, placed(full, codes.backspace).x + 2, 1e-9, 'F12 ends over Backspace')
  local columns, lines = layout.extentOf(full)
  expect.equal(columns, 22.5, 'the width')
  expect.equal(lines, 6.5, 'and the height, with the gap under the function row')
end)

test('the symbols pad types its symbols as text and its digits with Num Lock', function()
  local symbols = arrangement('Symbols').rows :: { layout.KeyRow }
  local texts, digits = 0, 0
  for _, key in layout.keysOf(symbols) do
    local action = key.source.action
    if action and action.kind == 'text' then
      texts += 1
    elseif action and action.kind == 'chord' then
      digits += 1
      expect.equal(table.concat(action.modifiers, '+'), 'numLock', 'a digit holds Num Lock')
    end
  end
  expect.equal(texts, 28, 'every symbol is text')
  expect.equal(digits, 11, 'the digits and the decimal point are chords')
  local columns, lines = layout.extentOf(symbols)
  expect.equal(columns, 12, 'the width')
  expect.equal(lines, 4, 'and the height')
end)

test('the Fn layer puts the keys that do not fit over the base board without moving any', function()
  local default = arrangement '65%'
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

test('configured arrangements replace the defaults and bring no layers of their own', function()
  local given = rows.arrangements { { name = 'Mine', rows = { { { code = codes.y } } } } }
  expect.equal(#given, 1, 'only the configured arrangement')
  expect.equal(next(given[1].layers), nil, 'with no default layer')
end)

test('define refuses arrangements that the schema alone accepts', function()
  local function refused(config: any, message: string): ()
    expect.raises(function()
      keyboard.define(config)
    end, message)
  end
  local function one(rowsGiven: any, layers: any?): any
    return { name = 'One', rows = rowsGiven, layers = layers }
  end
  refused({ arrangements = { one { { { code = 1, action = { kind = 'hide' } } } } } }, 'has a code and an action')
  refused(
    { arrangements = { one { { { action = { kind = 'layer', layer = 'absent' } } } } } },
    'names no layer: absent'
  )
  refused({ arrangements = { one({}, { base = {} }) } }, 'names a layer')
  refused({ arrangements = {} }, 'has at least one arrangement')
  refused({ arrangements = { one {}, one {} } }, 'names another arrangement too: One')
  refused({ arrangements = { { name = '', rows = {} } } }, 'name is a non')
  refused({ arrangement = 'Absent' }, 'names no arrangement: Absent')
  refused({ arrangement = 'Symbols', layer = 'fn' }, 'names no layer of the Symbols arrangement: fn')
  refused({ keyUnit = 0.01, gap = 0.01 }, 'gap is smaller than keyUnit')
end)

return test
