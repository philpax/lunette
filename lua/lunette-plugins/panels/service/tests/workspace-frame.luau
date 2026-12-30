-- Covers how the service converts frame-relative panel poses to runtime space for picking, drawing, and composition
-- layers, with the last persisted frame while no frame provider runs, and the provider's frame once one does.
local testing = require '@testing'
local expect = testing.expect
local contract = require '@lunette-contracts/panels'
local store = require '@lunette-plugins/session/workspace-frame-store'

local test = testing.suite()

type Texture = { read name: string, read getDimensions: () -> (number, number) }
type Layer = {
  read setViewport: () -> (),
  read setPosition: (Layer, number, number, number) -> (),
  read setOrientation: (Layer, number, number, number, number) -> (),
  read setDimensions: () -> (),
  read setCurve: () -> (),
}

-- A frame two metres along x, turned a quarter turn to the left, so frame -z is runtime -x.
local FRAME = lovr.math.newMat4():translate(2, 0, 0):rotate(math.pi / 2, 0, 1, 0)

local function start(entries: { any }): (testing.Native, testing.Session, contract.Service, testing.Context)
  local native = testing.native()
  store.write(FRAME, store.EYE_HEIGHT)
  local session = testing.boot(entries, { native = native })
  local observed = session:observe(contract.capability)
  return native, session, assert(observed.service), assert(observed.context)
end

local function window(native: testing.Native): testing.Window
  local made = native.newWindow(1)
  made.getTexture = function(): Texture
    return {
      name = 'pixels',
      getDimensions = function(): (number, number)
        return 2000, 1000
      end,
    }
  end
  return made
end

test('without a frame provider a panel is picked and drawn where the persisted frame carries it', function()
  local native, session, panels, owner = start {
    'frame',
    'theme',
    { id = 'panels', definition = require('../').definition, config = { style = { windowRadius = 0 } } },
  }
  local source = window(native)
  local panel = panels:fromWindow(owner, source, { pose = lovr.math.newMat4():translate(0, 1, -1), height = 1 })
  expect.equal(panel:raycast(vector.pack(0, 1, 0), vector.pack(0, 0, -1)), nil, 'the runtime pose is not the panel')
  local x, y, distance = panel:raycast(vector.pack(2, 1, 0), vector.pack(-1, 0, 0))
  assert(x and y and distance, 'a ray towards where the frame carries the panel hits it')
  expect.near(x, source.width / 2, 1e-3, 'at the centre across')
  expect.near(y, source.height / 2, 1e-3, 'and down')
  expect.near(distance, 1, 1e-5, 'the frame is rigid, so the distance is the runtime distance')
  table.clear(native.events.draw)
  panels:draw(native.events.pass)
  local planes = 0
  for _, call in native.events.draw do
    if call[1] == 'plane' then
      planes += 1
      local px, py, pz = lovr.math.mat4(call.transform):mul(call[2]):getPosition()
      expect.near(px, 1, 1e-5, 'the content draws in runtime space across')
      expect.near(py, 1, 1e-5, 'up')
      expect.near(pz, 0, 1e-5, 'and along')
    end
  end
  expect.equal(planes, 1, 'the content plane')
  session:close()
end)

test('a composition layer is posed in runtime space through the provider frame', function()
  local native, session, panels, owner = start {
    'frame',
    'workspace-frame',
    'theme',
    { id = 'panels', definition = require('../').definition, config = { rendering = 'layer' } },
  }
  local panel = panels:fromWindow(owner, window(native), { pose = lovr.math.newMat4():translate(0, 1, -1), height = 1 })
  local position: vector? = nil
  local angle: number? = nil
  local held = panel :: any
  held.claim.granted = true
  held.claim.layer = {
    setViewport = function() end,
    setPosition = function(_: Layer, px: number, py: number, pz: number): ()
      position = vector.pack(px, py, pz)
    end,
    setOrientation = function(_: Layer, turned: number): ()
      angle = turned
    end,
    setDimensions = function() end,
    setCurve = function() end,
  }
  panel:update()
  local placed = assert(position, 'the layer is posed')
  expect.near(placed.x, 1, 1e-5, 'across')
  expect.near(placed.y, 1, 1e-5, 'up')
  expect.near(placed.z, 0, 1e-5, 'along')
  expect.near(assert(angle), math.pi / 2, 1e-5, 'turned with the frame')
  session:close()
end)

return test
