-- Covers the rigid-follow arithmetic over generated hands and targets.
local testing = require '@testing'
local follow = require '../private/follow'
local expect = testing.expect
local test = testing.suite()

local TUNING = table.freeze {
  reach = 8,
  grabDeadZone = 0.006,
  scrollScale = 900,
  scrollDeadZone = 0.2,
  reachScale = 1.2,
  reachMinimum = 0.2,
  reachMaximum = 6,
  resizeMinimum = 0.15,
}

-- A deterministic generator, so a failure reproduces.
local function generator(seed: number): () -> number
  local state = seed
  return function(): number
    state = (state * 1103515245 + 12345) % 2147483648
    return state / 2147483648
  end
end

local function pose(random: () -> number): Mat4
  return lovr.math
    .newMat4()
    :translate(random() * 4 - 2, random() * 4 - 2, random() * 4 - 2)
    :rotate(random() * math.pi * 2, random() - 0.5, random() - 0.5, random() + 0.1)
end

local function same(actual: Mat4, expected: Mat4, label: string)
  local a, b = { actual:unpack(true) }, { expected:unpack(true) }
  for index = 1, 16 do
    expect.near(a[index], b[index], 1e-4, label)
  end
end

test('a hold keeps the target where it was at the starting hand and follows any other hand rigidly', function()
  local random = generator(7)
  for _ = 1, 50 do
    local hand, target, moved = pose(random), pose(random), pose(random)
    local hold = follow.hold(hand, target)
    local still, none = follow.drag(hold, hand, TUNING)
    expect.equal(none, nil, 'the starting hand is within the dead zone')
    expect.equal(still, hold, 'the hold waits for the hand to leave the dead zone')
    local after, followed = follow.drag(hold, moved, TUNING)
    expect.truthy(after.moving, 'the hold starts moving')
    local relative = lovr.math.newMat4(moved):invert():mul(assert(followed))
    same(relative, lovr.math.newMat4(hand):invert():mul(target), 'the target keeps its pose relative to the hand')
    local _, back = follow.drag(after, hand, TUNING)
    same(assert(back), target, 'a moving hold returns the target with the hand')
  end
end)

test('the depth axis stays within the reach limits, and a stopped push answers the same hold', function()
  local random = generator(11)
  for _ = 1, 50 do
    local hand = pose(random)
    local hold = follow.hold(hand, lovr.math.newMat4(hand):translate(0, 0, -(0.5 + random() * 4)))
    local deflection = (random() - 0.5) * 4
    for _ = 1, 20 do
      local pushed = follow.push(hold, deflection, 1, TUNING)
      local reach = pushed.reach + pushed.pushed
      expect.truthy(reach >= TUNING.reachMinimum - 1e-9 and reach <= TUNING.reachMaximum + 1e-9, 'within reach')
      if math.abs(deflection) < TUNING.scrollDeadZone then
        expect.equal(pushed, hold, 'a deflection within the dead zone does not push')
      end
      hold = pushed
    end
    expect.equal(follow.push(hold, deflection, 0, TUNING), hold, 'no time, no push')
  end
end)

test('a two-handed scale keeps the ratio of width to separation, bounded below by the resize minimum', function()
  local random = generator(13)
  for _ = 1, 50 do
    local start = { separation = 0.1 + random(), width = 0.2 + random() }
    local separation = random() * 2
    local width = follow.scale(start, separation, TUNING)
    if separation == 0 then
      expect.equal(width, nil, 'a zero separation has no scale')
    else
      local scaled = assert(width)
      expect.truthy(scaled >= TUNING.resizeMinimum, 'the minimum holds')
      if scaled > TUNING.resizeMinimum then
        expect.near(scaled / separation, start.width / start.separation, 1e-9, 'the ratio holds above the minimum')
      else
        expect.truthy(start.width / start.separation * separation <= TUNING.resizeMinimum + 1e-9, 'only the minimum')
      end
    end
  end
  expect.equal(follow.scale({ separation = 1, width = 1 }, 0, TUNING), nil, 'a zero separation has no scale')
  expect.equal(follow.scale({ separation = 1, width = 1 }, nil, TUNING), nil, 'an unknown separation has no scale')
  expect.equal(follow.separation(nil, vector.pack(0, 0, 0)), nil, 'an unknown hand has no separation')
  expect.near(assert(follow.separation(vector.pack(0, 0, 0), vector.pack(3, 4, 0))), 5, 1e-9, 'the distance')
end)

return test
