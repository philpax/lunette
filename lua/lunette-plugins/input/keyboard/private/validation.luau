-- Checks what the keyboard schema cannot express: references between arrangements, their rows, and their layers.

local keyboard = require '@lunette-contracts/keyboard'
local rows = require './rows'

local validation = {}

local function fail(path: string, problem: string): never
  error(string.format('option %s %s', path, problem), 0)
end

local function checkRows(layers: { [string]: boolean }, path: string, given: { read [number]: keyboard.KeyRow }): ()
  for index, row in given do
    for column, key in row do
      local keyPath = string.format('%s[%d][%d]', path, index, column)
      local action = key.action
      if key.code ~= nil and action ~= nil then
        fail(keyPath, 'has a code and an action; a key has one or the other')
      end
      if action and action.kind == 'layer' and not layers[action.layer] then
        fail(keyPath .. '.action.layer', 'names no layer: ' .. action.layer)
      end
    end
  end
end

local function checkBoard(path: string, board: rows.Board): ()
  local layers: { [string]: boolean } = { base = true }
  for layer, _ in board.layers do
    if layer == '' or layer == 'base' then
      fail(path .. '.layers', 'names a layer with a non-empty string other than base, not ' .. layer)
    end
    layers[layer] = true
  end
  checkRows(layers, path .. '.rows', board.rows)
  for layer, given in board.layers do
    checkRows(layers, path .. '.layers.' .. layer, given)
  end
end

-- Checks every arrangement, and that the saved arrangement and layer name one of them.
function validation.arrangements(arrangements: { read [number]: rows.Board }, arrangement: string?, layer: string?): ()
  if #arrangements == 0 then
    fail('arrangements', 'has at least one arrangement')
  end
  local named: { [string]: rows.Board } = {}
  for index, board in arrangements do
    local path = string.format('arrangements[%d]', index)
    if board.name == '' then
      fail(path .. '.name', 'is a non-empty string')
    end
    if named[board.name] then
      fail(path .. '.name', 'names another arrangement too: ' .. board.name)
    end
    named[board.name] = board
    checkBoard(path, board)
  end
  local chosen = if arrangement then named[arrangement] else arrangements[1]
  if not chosen then
    fail('arrangement', 'names no arrangement: ' .. tostring(arrangement))
  end
  if layer and layer ~= 'base' and not chosen.layers[layer] then
    fail('layer', string.format('names no layer of the %s arrangement: %s', chosen.name, layer))
  end
end

return validation
