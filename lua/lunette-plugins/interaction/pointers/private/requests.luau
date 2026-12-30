-- Validates what a mechanism passes to begin a session or constrain one. Each error names the caller of the service or
-- control method that received the value.
local plugin = require '@lunette-plugin'
local contracts = require '@lunette-contracts/interaction'
local subspace = require './subspace'

local requests = {}

type Constraint = contracts.Constraint
type Target = contracts.Target

function requests.constraints(value: unknown, operation: string): { Constraint }
  if type(value) ~= 'table' then
    error('interaction: ' .. operation .. ' constraints are a list, not a ' .. type(value), 3)
  end
  local list: { Constraint } = {}
  for index, constraint in ipairs(value :: { unknown }) do
    if type(constraint) ~= 'table' or type((constraint :: { [string]: unknown }).run) ~= 'function' then
      error('interaction: ' .. operation .. ' constraint ' .. index .. ' is a table with a run function', 3)
    end
    plugin.rejectUnknownFields(`interaction: {operation} constraint {index}`, constraint, { 'run', 'free' }, 3)
    subspace.validate((constraint :: { [string]: unknown }).free, `{operation} constraint {index}`)
    list[index] = constraint :: Constraint
  end
  return list
end

function requests.target(target: unknown): Target
  if type(target) ~= 'table' then
    error('interaction: begin needs a target, not a ' .. type(target), 3)
  end
  local fields = target :: { [string]: unknown }
  for _, method in { 'state', 'limit', 'apply' } do
    if type(fields[method]) ~= 'function' then
      error('interaction: a target has a ' .. method .. ' function', 3)
    end
  end
  for _, flag in { 'dead', 'hidden', 'transformLocked' } do
    if type(fields[flag]) ~= 'boolean' then
      error('interaction: a target has a boolean ' .. flag .. ', not a ' .. type(fields[flag]), 3)
    end
  end
  if type(fields.supports) ~= 'table' then
    error('interaction: a target lists the components it supports', 3)
  end
  if fields.surface ~= nil and type(fields.surface) ~= 'table' then
    error('interaction: a target surface is a surface, not a ' .. type(fields.surface), 3)
  end
  return target :: Target
end

function requests.request(request: unknown): contracts.SessionRequest
  if type(request) ~= 'table' then
    error('interaction: begin takes a request table, not a ' .. type(request), 3)
  end
  plugin.rejectUnknownFields('interaction: begin', request, {
    'target',
    'interactor',
    'constraints',
    'onInput',
    'onDetached',
    'onEnded',
    'keyRouting',
    'onKey',
    'onText',
    'coalesce',
    'edges',
    'chosenBy',
    'passKey',
    'historyKey',
  }, 3)
  local fields = request :: { [string]: unknown }
  for _, callback in { 'onInput', 'onDetached', 'onEnded', 'onKey', 'onText', 'passKey' } do
    if fields[callback] ~= nil and type(fields[callback]) ~= 'function' then
      error('interaction: a request ' .. callback .. ' is a function, not a ' .. type(fields[callback]), 3)
    end
  end
  for _, flag in { 'keyRouting', 'coalesce' } do
    if fields[flag] ~= nil and type(fields[flag]) ~= 'boolean' then
      error('interaction: a request ' .. flag .. ' is a boolean, not a ' .. type(fields[flag]), 3)
    end
  end
  if fields.chosenBy ~= nil and type(fields.chosenBy) ~= 'string' then
    error('interaction: a request chosenBy names a modifier, not a ' .. type(fields.chosenBy), 3)
  end
  if fields.historyKey ~= nil and type(fields.historyKey) ~= 'string' then
    error('interaction: a request historyKey is a string, not a ' .. type(fields.historyKey), 3)
  end
  local edges = fields.edges
  if edges ~= nil then
    if type(edges) ~= 'table' then
      error('interaction: a request edges is a table, not a ' .. type(edges), 3)
    end
    plugin.rejectUnknownFields('interaction: begin edges', edges, { 'horizontal', 'vertical' }, 3)
    local named = edges :: { [string]: unknown }
    if named.horizontal ~= nil and named.horizontal ~= 'left' and named.horizontal ~= 'right' then
      error('interaction: a horizontal edge is left or right, not ' .. tostring(named.horizontal), 3)
    end
    if named.vertical ~= nil and named.vertical ~= 'top' and named.vertical ~= 'bottom' then
      error('interaction: a vertical edge is top or bottom, not ' .. tostring(named.vertical), 3)
    end
  end
  return request :: contracts.SessionRequest
end

return requests
