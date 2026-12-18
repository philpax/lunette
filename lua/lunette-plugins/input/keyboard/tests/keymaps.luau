local testing = require '@testing'
local expect = testing.expect
local lunette = require '@lunette'
local keyboard = require '../'
local layout = require '../private/layout'
local virtualKeyboard = require '@testing/virtual-keyboard'
local fixture = require './support/board'

local test = testing.suite()

type Environment = fixture.Environment
local start, receiver, press = fixture.start, fixture.receiver, fixture.press

local KEYMAPS: { keyboard.Keymap } = {
  { name = 'Desktop' },
  { name = 'Swedish', layout = 'se' },
  { name = 'Dvorak', layout = 'us', variant = 'dvorak' },
}

local function events(env: Environment): any
  return assert(env.session.native).events
end

local function chooseKeymap(env: Environment, name: string): ()
  press(env, 'header/band/keymap/trigger')
  press(env, 'header/band/keymap/menu/' .. require('@lunette-contracts/ui-host').keyOf(name))
end

test('without keymaps the keyboard leaves the session keymap alone and shows no keymap dropdown', function()
  local env = start()
  expect.equal(events(env).keymap, nil, 'no keymap is set')
  expect.equal(env.board.panel:find 'header/band/keymap', nil, 'and there is nothing to choose')
  env.running:close()
  expect.equal(events(env).keymap, nil, 'nor when the keyboard stops')
end)

test('the first keymap applies at the start, and the dropdown lists every keymap', function()
  local env = start { keymaps = KEYMAPS }
  local applied = events(env).keymap
  expect.truthy(applied, 'the first keymap is set')
  expect.equal(applied.layout, nil, 'and an entry with only a name keeps the desktop layout')
  local dropdown = assert(env.board.panel:find 'header/band/keymap', 'the header has a keymap dropdown')
  expect.equal(dropdown.props.value, 'Desktop')
  local labels = {}
  for index, option in dropdown.props.options do
    labels[index] = option.label
  end
  expect.equal(table.concat(labels, ', '), 'Desktop, Swedish, Dvorak')
  env.running:close()
end)

test(
  'choosing a keymap sets it for the session, saves it, and returns to the desktop when the keyboard stops',
  function()
    local env = start { keymaps = KEYMAPS }
    chooseKeymap(env, 'Dvorak')
    local applied = events(env).keymap
    expect.equal(applied.layout, 'us', 'the layout is set')
    expect.equal(applied.variant, 'dvorak', 'with its variant')
    expect.equal(env.saves[#env.saves].keymap, 'Dvorak', 'the choice is saved')
    expect.equal(env.board.panel:find('header/band/keymap').props.value, 'Dvorak', 'and shown')
    env.running:close()
    expect.equal(next(events(env).keymap), nil, 'a stopped keyboard returns the session to the desktop keymap')
  end
)

test('a saved keymap applies at the start', function()
  local env = start { keymaps = KEYMAPS, keymap = 'Swedish' }
  expect.equal(events(env).keymap.layout, 'se')
  expect.equal(env.board.panel:find('header/band/keymap').props.value, 'Swedish')
  env.running:close()
end)

test('choosing a keymap releases a held key first', function()
  local env = start { keymaps = KEYMAPS }
  local _, received = receiver(env, true)
  virtualKeyboard.press(env.running, env.board.panel, 'q', 'right')
  expect.equal(#received.keys, 1, 'the held key typed')
  chooseKeymap(env, 'Swedish')
  local count = #received.keys
  for _ = 1, 60 do
    env.running:step()
  end
  expect.equal(#received.keys, count, 'the key held across the choice stops repeating')
  virtualKeyboard.release(env.running, 'right')
  env.running:close()
end)

test('the legends follow the seat when its layout changes', function()
  local env = start { keymaps = KEYMAPS, keymap = 'Swedish' }
  -- The fake seat's legend for the Q key depends on its layout: a quote outside US layouts.
  for _, seat in lunette.seats() do
    (seat :: any).characterFor = function(self: any, code: number): string?
      if code ~= 16 then
        return nil
      end
      return if self.layout == 'us' then 'q' else "'"
    end
  end
  chooseKeymap(env, 'Dvorak')
  env.running:step()
  expect.equal(virtualKeyboard.key(env.board.panel, 16).props.legend, 'q', 'the legend follows the US layout')
  chooseKeymap(env, 'Swedish')
  env.running:step()
  expect.equal(virtualKeyboard.key(env.board.panel, 16).props.legend, "'", 'and the Swedish one')
  env.running:close()
end)

test('a dead key shows the mark of its accent', function()
  local seat = {
    characterFor = function(): string?
      return nil
    end,
    symbolFor = function(_self: any, code: number): number?
      return if code == 13 then 0xfe51 else 0x1008ff00
    end,
  }
  expect.equal(layout.legendFor({ code = 13 }, seat :: any, {}), '´', 'a dead acute shows an acute')
  expect.equal(layout.legendFor({ code = 14 }, seat :: any, {}), '0x1008ff00', 'another symbol shows its value')
end)

test('define refuses keymaps that share a name or a saved keymap that names none', function()
  expect.raises(function()
    keyboard.define { keymaps = { { name = 'One' }, { name = 'One' } } }
  end, 'names another keymap too: One')
  expect.raises(function()
    keyboard.define { keymaps = { { name = 'One' } }, keymap = 'Two' }
  end, 'names no keymap: Two')
end)

return test
