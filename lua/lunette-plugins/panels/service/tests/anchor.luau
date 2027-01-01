-- Covers a window panel whose content request names an anchor: the edges that it leaves in place stay there at every size
-- that the client commits, late, rounded, or after the interaction service stopped waiting, without drift; another pose,
-- size, or bend ends it, and so does the time after the answer; and the panel tells what it waits for.
local testing = require '@testing'
local contract = require '@lunette-contracts/panels'
local vocabulary = require '@lunette-contracts/vocabulary'
local curved = require '@lunette-plugins/graphics/curved-surface'
local expect = testing.expect
local test = testing.suite()

type Environment = {
  native: testing.Native,
  session: testing.Session,
  panels: contract.Service,
  owner: testing.Context,
}

-- How long the anchor outlasts the client's answer.
local REST = 2

local function start(): Environment
  local native = testing.native()
  local session = testing.start {
    'theme',
    { id = 'panels', definition = require('../').definition },
  }
  local observed = session:observe(contract.capability)
  return { native = native, session = session, panels = observed.service, owner = observed.context }
end

-- A window panel of 800 by 600 logical pixels at a thousand pixels a metre.
local function open(env: Environment, curve: number?, axis: number?): (contract.Panel, testing.Window)
  local window = env.native.newWindow(1)
  window.width, window.height = 800, 600
  local panel = env.panels:fromWindow(env.owner, window, {
    pose = lovr.math.newMat4():translate(0.2, 1.4, -1.3):rotate(0.6, 0.1, 1, 0.2),
    width = 0.8,
    curve = curve,
    curveAxis = axis,
  })
  return panel, window
end

local function anchorOf(panel: contract.Panel, edges: vocabulary.ResizeEdges): vocabulary.Anchor
  return {
    pose = lovr.math.newMat4(panel.pose),
    width = panel.width,
    height = panel.height,
    curve = panel.curve,
    axis = panel.curveAxis,
    edges = edges,
  }
end

local function request(panel: contract.Panel, width: number, height: number, anchor: vocabulary.Anchor?): ()
  assert(panel.setContentSize)(panel, width, height, nil, anchor)
end

-- The place of a point of the panel, given by its shares of the width and the height.
local function placed(panel: contract.Panel, x: number, y: number): vector
  local shape = curved.surface(panel.width, panel.height, panel.curve, panel.curveAxis)
  local px, py, pz = curved.point(shape, x * shape.width, y * shape.height)
  return vector.pack(panel.pose:mul(px, py, pz))
end

local function together(first: vector, second: vector, label: string): ()
  expect.near(vector.magnitude(first - second), 0, 1e-6, label)
end

-- The client commits a size without answering the request.
local function commit(env: Environment, window: testing.Window, width: number, height: number): ()
  window.width, window.height = width, height
  env.panels:update(0.011)
end

test('the still corner stays at every size that the client commits, before and after its answer', function()
  for _, bend in { { 0, 0 }, { 0.8, 0 }, { -0.8, 0 }, { 0.7, 0.5 } } do
    local env = start()
    local panel, window = open(env, bend[1], bend[2])
    local still, centre = placed(panel, 1, 1), placed(panel, 0.5, 0.5)
    request(panel, 1000, 700, anchorOf(panel, { horizontal = 'left', vertical = 'top' }))
    env.panels:update(0.011)
    together(placed(panel, 0.5, 0.5), centre, 'the panel stays until the client commits')
    commit(env, window, 850, 610)
    together(placed(panel, 1, 1), still, 'a size on the way')
    window:answer(996, 690)
    env.panels:update(0.011)
    expect.near(panel.width, 0.996, 1e-12, 'the panel takes the size of whole cells')
    together(placed(panel, 1, 1), still, 'the answer')
    -- A client can answer with the size that it had and draw the new one a frame later.
    commit(env, window, 1000, 700)
    together(placed(panel, 1, 1), still, 'a size right after the answer')
    env.session:close()
  end
end)

test('a dimension without a moving edge grows about its middle', function()
  local env = start()
  local panel, window = open(env)
  local top, bottom = placed(panel, 0, 0), placed(panel, 0, 1)
  request(panel, 1000, 600, anchorOf(panel, { horizontal = 'right' }))
  window:answer(1000, 640)
  env.panels:update(0.011)
  local middle = (top + bottom) / 2
  together((placed(panel, 0, 0) + placed(panel, 0, 1)) / 2, middle, 'the middle of the still edge stays')
  expect.near(vector.magnitude(placed(panel, 0, 0) - top), 0.02, 1e-6, 'and the client chose the rest')
  env.session:close()
end)

test('a thousand commits leave no drift, and the size at the start has the exact pose at the start', function()
  local env = start()
  local panel, window = open(env, 0.7, 0.4)
  local before = { panel.pose:unpack(true) }
  local still = placed(panel, 0, 0)
  local anchor = anchorOf(panel, { horizontal = 'right', vertical = 'bottom' })
  local random = lovr.math.newRandomGenerator(7)
  for index = 1, 1000 do
    local width, height = random:random(200, 2000), random:random(200, 1500)
    request(panel, width, height, anchor)
    window:answer(width - width % 7, height - height % 16)
    env.panels:update(0.011)
    together(placed(panel, 0, 0), still, `commit {index}`)
  end
  request(panel, 800, 600, anchor)
  window:answer(800, 600)
  env.panels:update(0.011)
  for index, element in { panel.pose:unpack(true) } do
    expect.equal(element, before[index], `element {index}`)
  end
  env.session:close()
end)

test('a client that answers after the interaction service stopped waiting still leaves the corner in place', function()
  local env = start()
  local panel, window = open(env)
  local still = placed(panel, 0, 1)
  request(panel, 1000, 700, anchorOf(panel, { horizontal = 'right', vertical = 'top' }))
  assert(panel.abandonResize)(panel)
  for _ = 1, 10 do
    env.panels:update(REST)
  end
  window:answer(1000, 700)
  env.panels:update(REST)
  expect.near(panel.width, 1, 1e-12, 'the panel follows the late answer')
  together(placed(panel, 0, 1), still, 'from the corner that the request left in place')
  env.session:close()
end)

test('a size that the client takes on its own, a while after its answer, grows about the centre', function()
  local env = start()
  local panel, window = open(env)
  request(panel, 1000, 700, anchorOf(panel, { horizontal = 'right', vertical = 'bottom' }))
  window:answer(1000, 700)
  env.panels:update(0.011)
  local still = placed(panel, 0, 0)
  env.panels:update(REST * 0.9)
  commit(env, window, 900, 700)
  together(placed(panel, 0, 0), still, 'a size within the rest belongs to the request')
  env.panels:update(REST * 0.2)
  local pose = { panel.pose:unpack(true) }
  commit(env, window, 700, 500)
  expect.near(panel.width, 0.7, 1e-12, 'the panel follows its client')
  for index, element in { panel.pose:unpack(true) } do
    expect.equal(element, pose[index], 'and its pose stays')
  end
  env.session:close()
end)

test('another pose, size, bend, or request wins over a client that answers after it', function()
  local other = lovr.math.newMat4():translate(3, 1, -2)
  local cases: { [string]: (contract.Panel) -> () } = {
    pose = function(panel: contract.Panel): ()
      panel:setPose(other)
    end,
    size = function(panel: contract.Panel): ()
      panel:setSize(1.4)
    end,
    bend = function(panel: contract.Panel): ()
      panel:setCurve(0.5)
    end,
    request = function(panel: contract.Panel): ()
      request(panel, 1000, 700)
    end,
  }
  for name, change in cases do
    local env = start()
    local panel, window = open(env)
    request(panel, 1000, 700, anchorOf(panel, { horizontal = 'right', vertical = 'bottom' }))
    change(panel)
    local pose = { panel.pose:unpack(true) }
    window:answer(1000, 700)
    env.panels:update(0.011)
    expect.equal(panel.contentWidth, 1000, name .. ': the client answers')
    for index, element in { panel.pose:unpack(true) } do
      expect.equal(element, pose[index], name .. ': and the pose stays')
    end
    env.session:close()
  end
end)

test('a panel tells the sizes and the pose that belong to what it asked for', function()
  local env = start()
  local panel, window = open(env)
  expect.equal(panel:awaited(), nil, 'a panel that asked for nothing waits for nothing')
  request(panel, 1000, 700, anchorOf(panel, { horizontal = 'left' }))
  commit(env, window, 850, 650)
  local awaited = assert(panel:awaited(), 'the panel waits')
  expect.equal(awaited.contentWidth, 1000, 'the content width asked for')
  expect.equal(awaited.contentHeight, 700, 'and the height')
  expect.near(awaited.width, 1, 1e-12, 'the width in metres at the density')
  expect.near(awaited.height, 0.7, 1e-12, 'and the height')
  window:answer(1000, 700)
  env.panels:update(0.011)
  expect.equal(panel:awaited(), nil, 'the answer ends the wait')
  local pose = { panel.pose:unpack(true) }
  for index, element in { awaited.pose:unpack(true) } do
    expect.equal(element, pose[index], 'with the pose that it told')
  end
  env.session:close()
end)

return test
