-- Covers the subspace that a session's own constraints leave free: the intersection of their declarations, its change
-- with new constraints, and the refusal of a malformed declaration.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local fixture = require './support/sessions'
local expect = testing.expect
local test = testing.suite()

type State = interaction.TargetState

local X, Y, Z = vector.pack(1, 0, 0), vector.pack(0, 1, 0), vector.pack(0, 0, 1)

local function keep(_session: interaction.Session, state: State): State
  return state
end

local function declared(free: interaction.Freedom): interaction.Constraint
  return { run = keep, free = free }
end

-- Whether the basis spans exactly the given directions.
local function spans(basis: { read [number]: vector }, directions: { vector }): boolean
  if #basis ~= #directions then
    return false
  end
  for _, direction in directions do
    local rest = direction
    for _, unit in basis do
      rest -= unit * vector.dot(rest, unit)
    end
    if vector.magnitude(rest) > 1e-6 then
      return false
    end
  end
  return true
end

test('a session without declarations leaves every part free', function()
  local f = fixture()
  local control = assert(f.service:begin(f.owner, { target = f:target(f:surface()), constraints = { { run = keep } } }))
  local subspace = control.session.subspace
  expect.truthy(spans(subspace.translation, { X, Y, Z }), 'the position moves freely')
  expect.truthy(spans(subspace.rotation, { X, Y, Z }), 'the orientation turns freely')
  expect.truthy(subspace.scale and subspace.contentSize and subspace.curvature, 'every component is free')
  control:commit()
  f:close()
end)

test("the subspace intersects the constraints' declarations and follows new constraints", function()
  local f = fixture()
  local control = assert(f.service:begin(f.owner, {
    target = f:target(f:surface()),
    constraints = {
      declared { translation = { X, Y }, rotation = { vector.pack(0, 2, 0) } },
      declared { translation = { vector.pack(1, 0, 1), Y }, scale = false },
    },
  }))
  local subspace = control.session.subspace
  expect.truthy(spans(subspace.translation, { Y }), 'two planes leave the line they share')
  expect.near(vector.magnitude(subspace.translation[1]), 1, 1e-6, 'as a unit direction')
  expect.truthy(spans(subspace.rotation, { Y }), 'one axis leaves the orientation turning about it')
  expect.near(vector.magnitude(subspace.rotation[1]), 1, 1e-6, 'as a unit axis')
  expect.equal(subspace.scale, false, 'a fixed component stays fixed')
  expect.truthy(subspace.contentSize, 'an undeclared component stays free')

  control:setConstraints { declared { rotation = { Y } }, declared { rotation = { X } }, declared { translation = {} } }
  subspace = control.session.subspace
  expect.equal(#subspace.translation, 0, 'an empty translation fixes the position')
  expect.equal(#subspace.rotation, 0, 'two axes that differ fix the orientation')
  expect.truthy(subspace.scale, 'the earlier fixed component is free again')

  control:setConstraints {}
  expect.truthy(spans(control.session.subspace.translation, { X, Y, Z }), 'no constraints leave the position free')
  control:commit()
  f:close()
end)

test('a malformed declaration is refused at its caller', function()
  local f = fixture()
  local target = f:target(f:surface())
  for _, case in
    {
      { { translation = { 1 } }, 'is a vector' },
      { { translation = { vector.zero } }, 'nonzero length' },
      { { rotation = { X, Y } }, 'at most 1' },
      { { scale = 'no' }, 'is a boolean' },
      { { sideways = true }, 'unknown field sideways' },
    } :: { { any } }
  do
    expect.raises(function()
      f.service:begin(f.owner, { target = target, constraints = { declared(case[1]) } })
    end, case[2], case[2])
  end
  expect.raises(function()
    f.service:begin(f.owner, { target = target, constraints = { { run = keep, kind = 'assist' } :: any } })
  end, 'unknown field kind', 'a constraint holds only its run function and declaration')
  local control = assert(f.service:begin(f.owner, { target = target }))
  expect.raises(function()
    control:setConstraints { declared { translation = { X, Y, Z, X } } }
  end, 'at most 3', 'a new declaration is checked as well')
  control:commit()
  f:close()
end)

return test
