local testing = require '@testing'
local expect = testing.expect
local contract = require '@lunette-contracts/focus'
local focusPlugin = require '@lunette-plugins/input/focus'
local test = testing.suite()

test('the configured repeat policy reaches every seat and repeats a held local key', function()
  local native = testing.native()
  local session = testing.boot({
    'frame',
    { id = 'focus', definition = focusPlugin.definition, config = { repeatDelay = 0.25, repeatRate = 20 } },
  }, { native = native })
  local repeatPolicy = assert(native.events.keyRepeat, 'the policy reaches the native seats')
  expect.equal(repeatPolicy.delay, 0.25, 'the delay')
  expect.equal(repeatPolicy.rate, 20, 'the rate')
  local observed = session:observe(contract.capability)
  local focus, owner = assert(observed.service), assert(observed.context)
  local log: { boolean } = {}
  local target = focus:register(owner, {
    kind = 'local',
    receiver = {
      key = function(event: contract.KeyEvent): boolean
        log[#log + 1] = event.isRepeat
        return true
      end,
      text = function(): boolean
        return true
      end,
    },
    keymapSeat = nil,
    wantsKeyboard = true,
  })
  target:focus()
  local source = focus:newSource(owner, { mode = 'virtual' })
  expect.equal(source:press({ code = 14 }).kind, 'consumed', 'the held press')
  session:update(0.2)
  expect.equal(#log, 1, 'no repeat within the configured delay')
  session:update(0.08)
  expect.equal(#log, 2, 'a repeat after the configured delay')
  expect.equal(log[2], true, 'marked as a repeat')
  session:update(0.1)
  expect.equal(#log, 4, 'two more at the configured rate')
  source:release(14)
  session:close()
end)

return test
