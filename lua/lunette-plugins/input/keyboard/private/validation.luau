-- Checks what the keyboard schema cannot express: references between rows and layers.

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

function validation.board(board: rows.Board): ()
  local layers: { [string]: boolean } = { base = true }
  for layer, _ in board.layers do
    if layer == '' or layer == 'base' then
      fail('layers', 'names a layer with a non-empty string other than base, not ' .. layer)
    end
    layers[layer] = true
  end
  checkRows(layers, 'rows', board.rows)
  for layer, given in board.layers do
    checkRows(layers, 'layers.' .. layer, given)
  end
end

return validation
