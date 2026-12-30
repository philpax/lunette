-- Covers focus that follows a pointer: the local receiver that it leaves waits with what the user left in it, and keeps the
-- virtual keyboard, until it takes focus back, blurs, ends, or another target is chosen.
local testing = require '@testing'
local contract = require '@lunette-contracts/focus'
local expect = testing.expect
local test = testing.suite()

type Fixture = {
  session: testing.Session,
  service: contract.Service,
  owner: testing.Context,
  -- What the receivers heard, such as `field blur`, and the latest change.
  heard: { string },
  change: contract.Change?,
}

local function start(): Fixture
  local session = testing.boot { 'frame', 'focus' }
  local observed = session:observe(contract.capability)
  local f: Fixture = {
    session = session,
    service = assert(observed.service),
    owner = assert(observed.context),
    heard = {},
    change = nil,
  }
  f.service:onChanged(f.owner, {
    run = function(change: contract.Change): ()
      f.change = change
    end,
  })
  return f
end

local function receiver(f: Fixture, name: string, wantsKeyboard: boolean): contract.TargetHandle
  local function hears(what: string): () -> ()
    return function(): ()
      table.insert(f.heard, name .. ' ' .. what)
    end
  end
  local function declines(): boolean
    return false
  end
  return f.service:register(f.owner, {
    kind = 'local',
    wantsKeyboard = wantsKeyboard,
    receiver = { key = declines, text = declines, onFocus = hears 'focus', onBlur = hears 'blur' },
  })
end

local function heard(f: Fixture): string
  local line = table.concat(f.heard, ', ')
  table.clear(f.heard)
  return line
end

test('a field that a pointer leaves waits without a blur, and takes focus back without a focus', function()
  local f = start()
  local field, panel = receiver(f, 'field', true), receiver(f, 'panel', false)
  field:focus()
  expect.equal(heard(f), 'field focus', 'the field takes focus')
  expect.truthy(panel:follow(), 'the pointer moves onto the panel')
  expect.equal(heard(f), 'panel focus', 'and the field hears no blur')
  expect.truthy(field.suspended, 'the field waits')
  expect.equal(assert(f.change).suspended, field, 'and the change names it, so its keyboard stays')
  expect.truthy(field:follow(), 'the pointer moves back')
  expect.equal(heard(f), '', 'the field hears nothing, and the panel waits in turn')
  expect.falsy(field.suspended, 'the field holds focus')
  expect.equal(assert(f.change).suspended, nil, 'the panel wants no keyboard')
  f.session:close()
end)

test('choosing a target, blurring, and ending each end the wait', function()
  local f = start()
  local panel = receiver(f, 'panel', false)
  local function waiting(): contract.TargetHandle
    local field = receiver(f, 'field', true)
    field:focus()
    panel:follow()
    expect.truthy(field.suspended, 'the field waits')
    return field
  end
  local chosen = waiting()
  panel:focus()
  expect.falsy(chosen.suspended, 'a press on the panel that has focus already')
  expect.equal(assert(f.change).suspended, nil, 'which the listeners hear')
  local blurred = waiting()
  expect.truthy(blurred:blur(), 'a blur of the waiting field')
  expect.equal(assert(f.change).suspended, nil, 'ends its wait')
  expect.equal(f.service:focused(), panel, 'and leaves the focus alone')
  local ended = waiting()
  ended:destroy()
  expect.falsy(ended.suspended, 'and so does its end')
  panel:blur()
  expect.equal(assert(f.change).suspended, nil, 'which no later change names')
  f.session:close()
end)

return test
