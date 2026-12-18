local testing = require '@testing'
local expect = testing.expect
local keys = require '@lunette-contracts/keys'
local virtualKeyboard = require '@testing/virtual-keyboard'
local fixture = require './support/board'

local test = testing.suite()
local codes = keys.CODES

type Environment = fixture.Environment
local start, receiver, click, arrange, only =
  fixture.start, fixture.receiver, fixture.click, fixture.arrange, fixture.only

local function dropdown(env: Environment): any
  return env.board.panel:find 'header/band/arrangement'
end

local function lastSave(env: Environment): { [string]: unknown }
  return assert(env.saves[#env.saves], 'the keyboard saved')
end

test('the header lists every arrangement in a band dropdown, which shows the current one', function()
  local env = start()
  local node = assert(dropdown(env), 'the header has the dropdown')
  expect.equal(node.props.value, '65%', 'the first arrangement shows first')
  expect.equal(node.props.variant, 'band', 'drawn as the band draws its buttons')
  local labels = {}
  for index, option in node.props.options do
    labels[index] = option.label
  end
  expect.equal(table.concat(labels, ', '), '65%, Full size, Symbols', 'every arrangement is an option')
  env.running:close()
end)

test('choosing an arrangement shows its keys at its own size and saves the choice', function()
  local env = start()
  local _, received = receiver(env, true)
  local compactWidth = env.board.panel:size()
  arrange(env, 'Symbols')
  expect.equal(dropdown(env).props.value, 'Symbols', 'the dropdown shows the choice')
  expect.equal(virtualKeyboard.find(env.board.panel, 'q'), nil, 'the letters are gone')
  expect.truthy(env.board.panel:size() < compactWidth, 'the narrower pad shrinks the panel')
  local saved = lastSave(env)
  expect.equal(saved.arrangement, 'Symbols', 'the arrangement is saved')
  expect.equal(saved.layer, 'base', 'with its base layer')
  click(env, '@')
  expect.equal(received.texts[1], '@', 'a symbol types its text')
  click(env, '7')
  expect.equal(received.keys[1].code, codes.keypad7, 'a digit sends its keypad key')
  expect.equal(table.concat(received.keys[1].modifiers, '+'), 'numLock', 'with Num Lock')
  arrange(env, 'Full size')
  expect.truthy(virtualKeyboard.find(env.board.panel, 'F12'), 'the full-size board has a function row')
  expect.truthy(env.board.panel:size() > compactWidth, 'and is wider than the 65% board')
  env.running:close()
end)

test('switching arrangements releases a held key and resets the layer', function()
  local env = start()
  local _, received = receiver(env, true)
  click(env, 'fn')
  expect.truthy(virtualKeyboard.find(env.board.panel, 'F1'), 'the Fn layer shows')
  expect.equal(lastSave(env).layer, 'fn', 'and is saved')
  virtualKeyboard.press(env.running, env.board.panel, 'F1', 'right')
  expect.equal(#received.keys, 1, 'the held key typed')
  arrange(env, 'Full size')
  arrange(env, '65%')
  expect.equal(virtualKeyboard.find(env.board.panel, 'F1'), nil, 'the base layer shows again')
  local count = #received.keys
  for _ = 1, 60 do
    env.running:step()
  end
  expect.equal(#received.keys, count, 'the key held across the switch stops repeating')
  virtualKeyboard.release(env.running, 'right')
  env.running:close()
end)

test('a saved arrangement and layer show when the keyboard starts', function()
  local env = start { arrangement = '65%', layer = 'fn' }
  expect.truthy(virtualKeyboard.find(env.board.panel, 'F1'), 'the saved layer shows')
  env.running:close()
  local later = start { arrangement = 'Full size' }
  expect.equal(dropdown(later).props.value, 'Full size', 'the saved arrangement shows')
  expect.truthy(virtualKeyboard.find(later.board.panel, 'F12'), 'with its keys')
  later.running:close()
end)

test('a keyboard with one arrangement has no arrangement dropdown', function()
  local env = start(only { { { code = codes.y, label = 'y' } } })
  expect.equal(dropdown(env), nil)
  env.running:close()
end)

return test
