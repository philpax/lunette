local testing = require '@testing'
local flyout = require '../private/flyout'
local expect = testing.expect
local test = testing.suite()

local function pointing(row: string?, inside: boolean?, elsewhere: boolean?): flyout.Pointing
  return { row = row, inside = inside == true, elsewhere = elsewhere == true }
end

local function rest(state: flyout.State, at: flyout.Pointing, seconds: number): flyout.State
  for _ = 1, math.ceil(seconds / 0.05) do
    state = flyout.step(state, at, 0.05)
  end
  return state
end

test('resting on the row opens, and the submenu stays through the crossing to it', function()
  local state = flyout.step(flyout.closed, pointing 'launch', 0.05)
  expect.equal(state.open, nil, 'passing over the row opens nothing')
  state = rest(state, pointing 'launch', 0.2)
  expect.equal(state.open, 'launch')
  state = rest(state, pointing(), 0.3)
  expect.equal(state.open, 'launch', 'on neither for a short while')
  state = rest(state, pointing(nil, true), 2)
  expect.equal(state.open, 'launch', 'on the submenu')
  state = rest(state, pointing(), 0.5)
  expect.equal(state.open, nil, 'gone elsewhere')
end)

test('resting on another row closes it', function()
  local state = rest(flyout.closed, pointing 'launch', 0.2)
  state = rest(state, pointing(nil, false, true), 0.5)
  expect.equal(state.open, nil)
end)

test('a pressed submenu waits for a lifted fingertip to reach it', function()
  local state = rest(flyout.press 'launch', pointing(), 3)
  expect.equal(state.open, 'launch', 'nothing points at anything on the way')
  state = rest(state, pointing(nil, true), 0.1)
  state = rest(state, pointing(), 0.5)
  expect.equal(state.open, nil, 'once reached, leaving closes it')
end)

test('a dismissed submenu stays closed until the pointer leaves its row', function()
  local state = flyout.dismiss(flyout.press 'launch')
  state = rest(state, pointing 'launch', 1)
  expect.equal(state.open, nil)
  state = rest(state, pointing(), 0.1)
  state = rest(state, pointing 'launch', 0.2)
  expect.equal(state.open, 'launch')
end)

return test
