-- Covers a saved size without a content size: a window fits it in its own shape, whatever window saved it.
local testing = require '@testing'
local panels = require '@lunette-contracts/panels'
local tags = require '@lunette-contracts/tags'
local capture = require '../private/capture'
local format = require '../private/format'
local expect = testing.expect
local test = testing.suite()

local POSE = '1 0 0 0 0 1 0 0 0 0 1 0 0 1.5 -1 1'

local function restored(width: number, height: number): (panels.WindowPanel, testing.Session)
  local session = testing.boot { 'theme', 'frame', 'panels', 'tags' }
  local observed = session:observe(panels.capability)
  local owner = assert(observed.context)
  local source = session.native.newWindow(1)
  source.width, source.height = width, height
  local panel = assert(observed.service):fromWindow(owner, source)
  local entry: format.Entry =
    { kind = 'window', key = 'firefox', slot = 1, pose = POSE, width = 2, height = 1.6, tags = {} }
  capture.apply(owner, assert(session:observe(tags.capability).service), panel, entry)
  session:update()
  return panel, session
end

test('a window narrower than the saved size keeps the saved height and its own shape', function(): ()
  local panel, session = restored(1200, 1500)
  expect.near(panel.height, 1.6, 1e-6)
  expect.near(panel.width / panel.height, 1200 / 1500, 1e-6, 'the content is not stretched')
  session:close()
end)

test('a window wider than the saved size keeps the saved width and its own shape', function(): ()
  local panel, session = restored(1600, 800)
  expect.near(panel.width, 2, 1e-6)
  expect.near(panel.width / panel.height, 2, 1e-6, 'the content is not stretched')
  session:close()
end)

return test
