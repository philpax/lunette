-- Covers when the sizes reach the compositor: the monitor's once the compositor reports it, and each only as a change.
local testing = require '@testing'
local size = require '../'
local expect = testing.expect
local test = testing.suite()

local function start(native: testing.Native, config: size.Config?): testing.Session
  return testing.boot({
    'frame',
    { id = 'desktop/window-size', definition = size.definition, config = config },
  }, { native = native })
end

test('the monitor takes its size once the compositor reports it, and only once', function(): ()
  local native = testing.native()
  local output = table.remove(native.events.outputs)
  local session = start(native, { monitor = { width = 3840, height = 2160 }, largest = { width = 4096 } })
  local limit = assert(native.events.windowLimit)
  expect.truthy(limit.width == 4096 and limit.height == 8192, 'the limit applies before the compositor runs')
  session:update()
  expect.equal(#native.events.modes, 0, 'nothing is there to resize')
  table.insert(native.events.outputs, assert(output))
  session:update()
  session:update()
  expect.equal(#native.events.modes, 1, 'one change')
  local mode = native.events.modes[1]
  expect.truthy(mode.width == 3840 and mode.height == 2160, 'to the size that was asked for')
  expect.equal(mode.scale, nil, 'which leaves the scale to the plugin that owns it')
  session:close()
end)

test('a monitor that has its size already is left alone', function(): ()
  local native = testing.native()
  native.events.outputs[1].width, native.events.outputs[1].height = 2560, 1440
  local session = start(native)
  session:update()
  expect.equal(#native.events.modes, 0)
  session:close()
end)

return test
