local testing = require '@testing'
local surfaces = require '@lunette-contracts/surfaces'
local definition = require('../').definition
local memory = require '../private/memory'
local expect = testing.expect
local test = testing.suite()

-- A keyed surface that is neither a toolkit panel nor the keyboard, which records what is done to it.
local function keyed(key: string?): any
  local surface = {
    dead = false,
    placementKey = key,
    pose = lovr.math.newMat4():translate(0, 1.5, -1),
    width = 0.4,
    height = 0.3,
    sized = 0,
    raycast = function(): ()
      return nil
    end,
  }
  surface.setPose = function(self: any, pose: Mat4): ()
    self.pose:set(pose)
  end
  surface.setSize = function(self: any, width: number?): ()
    self.width = width
    self.sized += 1
  end
  return surface
end

-- Starts placement memory with saved placements, in the current format unless `config` gives the whole configuration,
-- and offers the surfaces to it. `saves` receives what it saves.
local function start(
  placed: { [string]: any },
  offered: { any },
  config: any?,
  saves: { { [string]: unknown } }?
): testing.Session
  local session = testing.boot({ 'frame', 'surfaces', 'drops' }, {
    save = function(_id: string, changes: { [string]: unknown }): ()
      if saves then
        table.insert(saves, changes)
      end
    end,
  })
  session:use(definition, config or { placements = { format = 1, entries = placed } })
  local observed = session:observe(surfaces.capability)
  observed.service:offer(observed.context, {
    name = 'test',
    list = function(): { any }
      return offered
    end,
  })
  return session
end

test('a capture and its application return a surface to its pose and width', function()
  local source = keyed 'source'
  source.pose:set(lovr.math.mat4():translate(0.3, 1.2, -0.7):rotate(0.6, 0, 1, 0))
  source.width = 0.55
  local placement = assert(memory.capture(source))
  local target = keyed 'target'
  memory.apply(target, placement)
  for index, value in { source.pose:unpack(true) } do
    expect.near(({ target.pose:unpack(true) })[index], value, 1e-6, `pose component {index}`)
  end
  expect.near(target.width, 0.55, 1e-9, 'the width')
end)

test('a surface without a way to resize saves no width, and one without a pose saves nothing', function()
  local fixed = keyed 'fixed'
  fixed.setSize = nil
  expect.equal(assert(memory.capture(fixed)).width, nil)
  local unposed = keyed 'unposed'
  unposed.pose = nil
  expect.equal(memory.capture(unposed), nil)
end)

test('an offered keyed surface returns to its saved placement once, and an unkeyed one is left alone', function()
  local remembered, other, unkeyed = keyed 'remembered', keyed 'other', keyed(nil)
  local session = start({
    remembered = { position = vector.create(0.5, 1.2, -1), rotation = { 0, 0, 1, 0 }, width = 0.6 },
    unkeyed = { position = vector.create(9, 9, 9), rotation = { 0, 0, 1, 0 } },
  }, { remembered, other, unkeyed })
  session:update()
  expect.near(vector.pack(remembered.pose:getPosition()).x, 0.5, 1e-6, 'the saved surface returns')
  expect.near(remembered.width, 0.6, 1e-9, 'at its saved width')
  expect.near(vector.pack(other.pose:getPosition()).x, 0, 1e-6, 'a key with no placement stays at its pose')
  expect.near(vector.pack(unkeyed.pose:getPosition()).x, 0, 1e-6, 'an unkeyed surface is not placed')
  remembered.pose:set(lovr.math.mat4():translate(2, 1, -1))
  session:update()
  expect.near(vector.pack(remembered.pose:getPosition()).x, 2, 1e-6, 'a restored surface is not placed again')
  expect.equal(remembered.sized, 1, 'or sized again')
  session:close()
end)

test(
  'a placement saved before the workspace frame applies unchanged where no current placement holds its key',
  function()
    local legacy, both = keyed 'legacy', keyed 'both'
    local session = start({}, { legacy, both }, {
      placements = {
        format = 1,
        entries = { both = { position = vector.create(0.2, 1, -1), rotation = { 0, 0, 1, 0 } } },
      },
      placed = {
        legacy = { position = vector.create(0.4, 1.1, -2), rotation = { 0.5, 0, 1, 0 } },
        both = { position = vector.create(8, 8, 8), rotation = { 0, 0, 1, 0 } },
      },
    })
    session:update()
    local x, y, z, angle = legacy.pose:getPose()
    expect.near(x, 0.4, 1e-6, 'a runtime-space position is its position in the default frame')
    expect.near(y, 1.1, 1e-6, 'its height')
    expect.near(z, -2, 1e-6, 'its depth')
    expect.near(angle, 0.5, 1e-6, 'and its rotation')
    expect.near(vector.pack(both.pose:getPosition()).x, 0.2, 1e-6, 'the current placement wins over the earlier one')
    session:close()
  end
)

test('a drop saves the current format, and a later format is neither applied nor overwritten', function()
  local saves: { { [string]: unknown } } = {}
  local dropped = keyed 'dropped'
  local session = start({}, { dropped }, nil, saves)
  session:update()
  dropped.pose:set(lovr.math.mat4():translate(0.3, 1.4, -0.9))
  session:drop(dropped)
  expect.equal(#saves, 1, 'a drop saves')
  local saved = saves[1].placements :: any
  expect.equal(saved.format, 1, 'in the current format')
  expect.near(saved.entries.dropped.position.x, 0.3, 1e-6, 'with the dropped placement')
  expect.equal(saves[1].placed, nil, 'and never writes the earlier key')
  session:close()

  -- A later entry that this version could read as a placement is still not applied.
  local valid = { position = vector.create(4, 4, 4), rotation = { 0, 0, 1, 0 } }
  for _, placements in { { format = 2, entries = { later = valid } }, { format = 2 } } do
    table.clear(saves)
    local later = keyed 'later'
    session = start({}, { later }, {
      placements = placements,
      placed = { later = { position = vector.create(5, 5, 5), rotation = { 0, 0, 1, 0 } } },
    }, saves)
    local logs = (session.native :: any).events.logs
    expect.truthy(string.find(logs[#logs][1], 'format 2', 1, true), 'the later format is reported')
    session:update()
    expect.near(vector.pack(later.pose:getPosition()).x, 0, 1e-6, 'a later format places nothing')
    session:drop(later)
    expect.equal(#saves, 0, 'and a drop does not overwrite it')
    session:close()
  end
end)

test('a surface that gains its key after it is first offered is not moved to a saved placement', function()
  local late = keyed(nil)
  local session = start({ late = { position = vector.create(0.7, 1.2, -1), rotation = { 0, 0, 1, 0 } } }, { late })
  session:update()
  late.placementKey = 'late'
  session:update()
  expect.near(vector.pack(late.pose:getPosition()).x, 0, 1e-6, 'a surface keyed as it is torn off stays in hand')
  session:close()
end)

return test
