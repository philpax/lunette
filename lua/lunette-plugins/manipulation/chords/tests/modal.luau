-- Covers the modal state of a keyboard manipulation: an axis key constrains to its axis, the same key again switches
-- from the target's axes to the workspace frame's, and a third press clears the constraint; a plane key constrains to
-- the plane that excludes its axis; a scale takes no constraint; and the typed value takes digits, one period, a minus
-- that switches its sign, and Backspace, including negative and decimal values, from the text that keys type.
local testing = require '@testing'
local modal = require '../private/modal'
local expect = testing.expect
local test = testing.suite()

local function described(state: modal.State): string
  local constraint = state.constraint
  if constraint.kind == 'free' then
    return 'free'
  end
  return `{constraint.kind} {constraint.axis} {constraint.axes}`
end

test(
  "the same axis key switches from the target's axes to the frame's, then clears, and another key starts again",
  function()
    local state = modal.new 'move'
    expect.equal(described(state), 'free', 'a manipulation starts unconstrained')
    expect.truthy(modal.constrain(state, 1, false), 'the x key constrains')
    expect.equal(described(state), 'axis 1 target', "to the target's x axis")
    modal.constrain(state, 1, false)
    expect.equal(described(state), 'axis 1 frame', "and again to the workspace frame's")
    expect.truthy(modal.constrain(state, 1, false), 'a third press changes the constraint')
    expect.equal(described(state), 'free', 'by clearing it, as in Blender')
    modal.constrain(state, 1, false)
    expect.equal(described(state), 'axis 1 target', "and a fourth starts the cycle again with the target's axes")
    modal.constrain(state, 1, false)
    modal.constrain(state, 2, false)
    expect.equal(described(state), 'axis 2 target', "another axis starts with the target's axes")
  end
)

test('a plane key constrains to the plane that excludes its axis, and cycles as an axis key does', function()
  local state = modal.new 'move'
  modal.constrain(state, 3, true)
  expect.equal(described(state), 'plane 3 target', 'Shift+Z constrains to the plane that excludes z')
  modal.constrain(state, 3, true)
  expect.equal(described(state), 'plane 3 frame', 'and again switches to the frame')
  modal.constrain(state, 3, true)
  expect.equal(described(state), 'free', 'and a third time clears it')
  modal.constrain(state, 3, true)
  modal.constrain(state, 3, false)
  expect.equal(described(state), 'axis 3 target', 'the axis key of the same axis is a new constraint')
  local turning = modal.new 'rotate'
  modal.constrain(turning, 2, true)
  expect.equal(described(turning), 'plane 2 target', 'a rotation takes a plane too')
end)

test('a scale is uniform, so no axis or plane constrains it', function()
  local state = modal.new 'scale'
  expect.falsy(modal.constrain(state, 1, false), 'an axis key changes nothing')
  expect.falsy(modal.constrain(state, 2, true), 'nor does a plane key')
  expect.equal(described(state), 'free')
end)

-- Types each character in turn, with `<` for Backspace, and answers the typed text and value.
local function typed(keys: string): (string, number?)
  local state = modal.new 'move'
  for index = 1, #keys do
    local character = string.sub(keys, index, index)
    if character == '<' then
      modal.erase(state)
    else
      modal.type(state, character)
    end
  end
  return modal.text(state), modal.value(state)
end

test('digits, one period, and a minus that switches the sign type negative and decimal values', function()
  expect.equal(modal.value(modal.new 'move'), nil, 'nothing is typed at the start')
  local cases: { { string } } = {
    { '25', '25' },
    { '1.5', '1.5' },
    { '-1.5', '-1.5' },
    { '1.5-', '-1.5' },
    { '-2-', '2' },
    { '0.2.5', '0.25' },
    { '.5', '.5' },
  }
  for _, case in cases do
    local keys, wanted = case[1], case[2]
    local text, value = typed(keys)
    expect.equal(text, wanted, `typing {keys} shows`)
    expect.equal(value, tonumber(wanted), `typing {keys} gives`)
  end
  local _, minus = typed '-'
  expect.equal(minus, 0, 'a lone minus is a value of zero, so the minus already sets the value')
  local _, period = typed '.'
  expect.equal(period, 0, 'and so is a lone period')
end)

test('Backspace erases the last digit or period, then the sign, until nothing is typed', function()
  local text, value = typed '-1.5<'
  expect.equal(text, '-1.', 'Backspace erases the last digit')
  expect.equal(value, -1)
  text, value = typed '-1.5<<<'
  expect.equal(text, '-', 'then the period and the digits')
  text, value = typed '-1.5<<<<'
  expect.equal(text, '', 'then the sign')
  expect.equal(value, nil, 'which leaves nothing typed')
  local state = modal.new 'move'
  expect.falsy(modal.erase(state), 'Backspace with nothing typed erases nothing')
end)

test('a value stops at twelve characters, and typed text maps to the characters of a value', function()
  local text = typed '12345678901234'
  expect.equal(text, '123456789012', 'further digits are ignored')
  expect.equal(modal.character '7', '7', 'a digit types its digit')
  expect.equal(modal.character '.', '.', 'a period types a period')
  expect.equal(modal.character ',', '.', 'and so does a comma, the decimal mark of many layouts')
  expect.equal(modal.character '-', '-', 'a minus types a minus')
  expect.equal(modal.character 'x', nil, 'a letter types nothing')
  expect.equal(modal.character '&', nil, 'nor does a symbol')
  expect.equal(modal.axisOf 'y', 2, 'Y names the y axis')
end)

test('the next axis follows X, Y, Z, and then none, with the axes that the constraint already follows', function()
  local state = modal.new 'move'
  local seen: { string } = {}
  local function record(): ()
    local constraint = state.constraint
    table.insert(
      seen,
      if constraint.kind == 'free' then 'free' else `{constraint.kind} {constraint.axis} {constraint.axes}`
    )
  end
  for _ = 1, 4 do
    modal.cycle(state)
    record()
  end
  expect.equal(table.concat(seen, ', '), 'axis 1 target, axis 2 target, axis 3 target, free', 'one turn')
  table.clear(seen)
  modal.constrain(state, 2, false)
  modal.constrain(state, 2, false)
  modal.cycle(state)
  record()
  modal.constrain(state, 2, true)
  modal.cycle(state)
  record()
  expect.equal(
    table.concat(seen, ', '),
    'axis 3 frame, axis 1 target',
    "the workspace's axes stay, and a plane starts over"
  )
  expect.falsy(modal.cycle(modal.new 'scale'), 'a scale takes no axis')
end)

return test
