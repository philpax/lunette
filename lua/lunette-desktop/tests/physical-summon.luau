-- The menu binding on the shipped desktop: where it opens the menu, and when it closes it.
local testing = require '@testing'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()
local EYES = vector.create(0, 1.5, 0)

local function list(): any
  return assert(f.ui:panel 'desktop/menu/list')
end

local function shown(): boolean
  return not list():surface().hidden
end

local function look(yaw: number): ()
  f.native.events.headPose:set(lovr.math.newMat4():translate(EYES):rotate(yaw, 0, 1, 0))
end

local function summon(): ()
  physical.chord(f, 'lgui', 'm')
  physical.run(f, 6)
end

local function ahead(yaw: number): boolean
  local x, y, z = lovr.math.newMat4():rotate(yaw, 0, 1, 0):mul(0, 0, -1, 0)
  local toward = vector.create(list():pose():getPosition()) - EYES
  local nx, ny, nz = list():pose():mul(0, 0, 1, 0)
  return vector.angle(toward, vector.create(x, y, z)) < 1e-3 and vector.angle(-toward, vector.create(nx, ny, nz)) < 1e-3
end

test('the binding opens the menu ahead of the user without a wrist, and closes it while it has the keys', function()
  expect.falsy(shown(), 'closed at first')
  look(1)
  summon()
  expect.truthy(shown() and ahead(1), 'it opens where the user looks, and faces the user')
  summon()
  expect.falsy(shown(), 'the binding closes it again')
end)

test('a menu in view stays where it is, and one out of view comes to the user', function()
  look(0)
  physical.point(f, 'window')
  physical.away(f)
  physical.click(f, 2)
  physical.run(f, 6)
  local x, y, z = list():pose():getPosition()
  look(0.1)
  physical.chord(f, 'lgui', 'm')
  physical.run(f, 6)
  local nx, ny, nz = list():pose():getPosition()
  local moved = vector.magnitude(vector.create(nx, ny, nz) - vector.create(x, y, z)) > 1e-3
  local inView = vector.angle(vector.create(x, y, z) - EYES, vector.create(-math.sin(0.1), 0, -math.cos(0.1)))
    < math.rad(35)
  expect.equal(moved, not inView, 'it moves only when the user could not see it')
  -- The keys go elsewhere, and the user turns away.
  physical.point(f, 'other')
  look(2.5)
  summon()
  expect.truthy(ahead(2.5), 'it comes to the user')
end)

test('a click on empty space closes the menu that the binding opened', function()
  physical.away(f)
  physical.click(f)
  physical.run(f, 2)
  expect.falsy(shown(), 'like the one that a right click opened')
  physical.close(f)
end)

return test
