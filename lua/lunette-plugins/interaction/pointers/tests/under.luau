-- Covers what lies under a pointer, its panel and the part of it, and when the user's motion is reported.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local start = require './support/sessions'
local expect = testing.expect
local test = testing.suite()

local function input(x: number, moved: boolean, pressed: boolean?): interaction.Input
  return {
    origin = vector.create(x, 0, 0),
    direction = vector.create(0, 0, -1),
    buttons = { left = pressed == true },
    grip = false,
    dt = 0.016,
    moved = moved,
  }
end

test('a titlebar stands for its panel, and a surface divides itself into a frame and content', function()
  local f = start()
  local panel, titlebar = f:surface(), f:surface()
  local fields = titlebar :: any
  fields.grabTarget = function(): any
    return panel
  end
  fields.frameAt = function(_self: any, x: number, _y: number): boolean
    return x < 0.5
  end
  local pointer = f:pointer 'mouse'
  expect.equal(f.service:under 'mouse', nil, 'nothing at first')
  pointer:update(input(-0.2, true), { titlebar :: any })
  local under = assert(f.service:under 'mouse')
  expect.equal(under.surface, titlebar :: any, 'the surface that the ray hits')
  expect.equal(under.panel, panel :: any, 'the panel that it stands for')
  expect.equal(under.part, 'frame', 'on its frame')
  pointer:update(input(0.2, true), { titlebar :: any })
  expect.equal(assert(f.service:under 'mouse').part, 'content', 'and beside it')
  pointer:update(input(0.2, true), { panel :: any })
  expect.equal(assert(f.service:under 'mouse').part, 'content', 'a surface without a frame is content')
  f:close()
end)

test('a pointer that hides answers with where it rests', function()
  local f = start()
  local panel = f:surface()
  local rests = true
  f.service:newPointer(f.owner, {
    kind = 'mouse',
    resting = function(): (any, number?, number?)
      return if rests then panel else nil, 0.1, 0.1
    end,
  })
  expect.equal(assert(f.service:under 'mouse').surface, panel :: any, 'the resting surface')
  rests = false
  expect.equal(f.service:under 'mouse', nil, 'or nothing')
  f:close()
end)

test('motion is reported once the update has found what lies there, and after a held button or a session', function()
  local f = start()
  local panel = f:surface()
  local heard: { string } = {}
  f.service:onMotion(f.owner, {
    run = function(_pointer: interaction.Pointer, under: interaction.Under?): ()
      table.insert(heard, if under then under.part else 'nothing')
    end,
  })
  local pointer = f:pointer 'mouse'
  pointer:update(input(0, false), { panel :: any })
  expect.equal(table.concat(heard, ' '), '', 'a surface that comes under a still pointer is no motion')
  pointer:update(input(0, true), { panel :: any })
  pointer:update(input(5, true), {})
  expect.equal(table.concat(heard, ' '), 'content nothing', 'each motion, with what it reached')
  table.clear(heard)
  pointer:update(input(0, true, true), { panel :: any })
  pointer:update(input(5, true, true), {})
  expect.equal(#heard, 0, 'none while the button is held')
  pointer:update(input(5, false), {})
  expect.equal(table.concat(heard, ' '), 'nothing', 'and one at its release')
  table.clear(heard)
  local control = assert(f.service:begin(f.owner, { target = f:target(panel), interactor = pointer }))
  pointer:update(input(0.1, true), { panel :: any })
  control:commit()
  expect.equal(#heard, 0, 'none during a session')
  pointer:update(input(0.1, false), { panel :: any })
  expect.equal(table.concat(heard, ' '), 'content', 'and one after it')
  f:close()
end)

return test
