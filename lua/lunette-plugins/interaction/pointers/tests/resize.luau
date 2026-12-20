-- Covers resize sessions on window panels: a session follows the size the client commits at the kept density, its drop
-- and its history entry wait for the client's answer or for the deadline, undo and redo request the other size and the
-- entry then expects what the client answered, a cancellation requests the start size again, and a monitor mirror
-- refuses a content size.
local testing = require '@testing'
local lunette = require '@lunette'
local panelsContract = require '@lunette-contracts/panels'
local interaction = require '@lunette-contracts/interaction'
local history = require '@lunette-contracts/history'
local drops = require '@lunette-contracts/drops'
local expect = testing.expect
local test = testing.suite()

type Environment = {
  session: testing.Session,
  native: testing.Native,
  panels: testing.Observed<panelsContract.Service>,
  interaction: testing.Observed<interaction.Service>,
  history: history.Service,
  drops: number,
  close: () -> (),
}

-- The deadline the interaction service waits for a client to answer a request.
local DEADLINE = 1

local function start(): Environment
  local native = testing.native()
  local seat = lunette.newSeat { name = 'resize-sessions' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  local session = testing.boot(
    { 'frame', 'theme', 'panels', 'drops', 'focus', 'surfaces', 'interaction', 'history' },
    { native = native }
  )
  local env: Environment = {
    session = session,
    native = native,
    panels = session:observe(panelsContract.capability),
    interaction = session:observe(interaction.capability),
    history = assert(session:observe(history.capability).service),
    drops = 0,
    -- The default seat goes first, because closing the session checks that every native resource is gone.
    close = function(): ()
      seat:destroy()
      session:close()
    end,
  }
  local observed = session:observe(drops.capability)
  assert(observed.service):onDropped(assert(observed.context), {
    run = function(_drop: drops.Drop): ()
      env.drops += 1
    end,
  })
  return env
end

-- A window panel of 800 by 600 logical pixels at a thousand pixels a metre.
local function window(env: Environment, id: number): (panelsContract.Panel, testing.Window)
  local source = env.native.newWindow(id)
  source.width, source.height = 800, 600
  local panel = assert(env.panels.service):fromWindow(assert(env.panels.context), source, {
    pose = lovr.math.newMat4():translate(0, 0, -2),
    width = 0.8,
  })
  return panel, source
end

local function begin(env: Environment, surface: interaction.Surface): interaction.SessionControl
  local service = assert(env.interaction.service)
  return assert(service:begin(assert(env.interaction.context), { target = assert(service:targetFor(surface)) }))
end

local function resize(env: Environment, surface: interaction.Surface, width: number, height: number): ()
  local control = begin(env, surface)
  control:propose { contentSize = { width = width, height = height } }
  control:commit()
end

-- The client answers the last request with a size, and a frame passes for the panel and the interaction service to see
-- it.
local function answer(env: Environment, source: testing.Window, width: number, height: number): ()
  source:answer(width, height)
  assert(env.panels.service):update()
  env.session:update(0.016)
end

-- The client commits a size without answering the request yet.
local function commit(env: Environment, source: testing.Window, width: number, height: number): ()
  source.width, source.height = width, height
  assert(env.panels.service):update()
  env.session:update(0.016)
end

local function change(env: Environment, index: number): ({ [string]: unknown }, { [string]: unknown })
  local entry = env.history:view().entries[index]
  local values = entry.changes[1]
  return values.before :: { [string]: unknown }, values.after :: { [string]: unknown }
end

local function size(values: { [string]: unknown }): string
  local content = values.contentSize :: { width: number, height: number }
  return content.width .. 'x' .. content.height
end

local function reason(outcome: history.Outcome): string?
  return if outcome.kind == 'refused' then outcome.reason else nil
end

test('a resize follows the size the client commits, and its entry waits for the answer', function()
  local env = start()
  local panel, source = window(env, 1)
  local control = begin(env, panel :: any)
  local state = control:propose { contentSize = { width = 1000.4, height = 700 } }
  expect.equal(source.requests[1].width, 1000, 'the request in whole pixels')
  expect.equal(size(state :: any), '800x600', 'the state reports the committed size, not the request')
  control:commit()
  expect.falsy(control.session.live, 'the owner hears the commit at once')
  expect.equal(env.drops, 0, 'the drop waits for the client')
  expect.equal(#env.history:view().entries, 0, 'the entry waits for the client')
  commit(env, source, 1000, 700)
  expect.equal(#env.history:view().entries, 0, 'a size that arrives before the answer leaves the entry waiting')
  answer(env, source, 1000, 700)
  expect.equal(env.drops, 1, 'the drop follows the answer')
  expect.equal(#env.history:view().entries, 1, 'the entry follows the answer')
  local before, after = change(env, 1)
  expect.equal(size(before), '800x600', 'the size before')
  expect.equal(size(after), '1000x700', 'the size the client committed')
  expect.equal(after.scale, nil, 'a resize records no scale')
  expect.equal(env.history:view().entries[1].label, 'resize Fixture window')
  expect.near(panel.width, 1, 1e-12, 'the width at the kept density')
  expect.near(panel.height, 0.7, 1e-12, 'the height at the kept density')
  env.close()
end)

test('a client that answers with another size is recorded with it at once', function()
  local env = start()
  local panel, source = window(env, 2)
  resize(env, panel :: any, 1000, 700)
  -- A terminal rounds its size to whole character cells.
  answer(env, source, 996, 690)
  expect.near(panel.width, 0.996, 1e-12, 'the panel follows the size the client chose')
  expect.falsy(panel.resizing, 'the answer settles the request')
  expect.equal(env.drops, 1, 'the answer publishes the drop')
  local _, after = change(env, 1)
  expect.equal(size(after), '996x690', 'the entry holds the size the client committed')
  resize(env, panel :: any, 1200, 700)
  answer(env, source, 1196, 700)
  expect.equal(#env.history:view().entries, 2, 'the next resize waits only for its own answer')
  env.close()
end)

test('a client that never answers records nothing at the deadline, keeps its size, and stops the wait', function()
  local env = start()
  local panel, _source = window(env, 3)
  resize(env, panel :: any, 1000, 700)
  env.session:update(DEADLINE / 2)
  expect.equal(env.drops, 0, 'the drop waits until the deadline')
  env.session:update(DEADLINE)
  expect.equal(env.drops, 1, 'the deadline publishes the drop')
  expect.equal(#env.history:view().entries, 0, 'an unchanged size records no entry')
  expect.near(panel.width, 0.8, 1e-12, 'the panel keeps the size the client kept')
  expect.falsy(panel.resizing, 'the panel stops waiting for the client')
  env.close()
end)

test('undo refuses while a resize waits, then requests the earlier size and follows the answer', function()
  local env = start()
  local panel, source = window(env, 4)
  local moved, _ = window(env, 5)
  local control = begin(env, moved :: any)
  control:propose { pose = lovr.math.newMat4():translate(1, 0, -2) }
  control:commit()
  resize(env, panel :: any, 1000, 700)
  expect.equal(reason(env.history:undo()), 'a resize is waiting for its application', 'no older entry applies first')
  answer(env, source, 1000, 700)
  expect.equal(env.history:undo().kind, 'applied', 'the undo applies once the resize is recorded')
  expect.equal(source.requests[#source.requests].width, 800, 'the undo requests the earlier width')
  expect.equal(reason(env.history:redo()), 'the panel is resizing', 'the redo waits for the client')
  answer(env, source, 800, 600)
  expect.equal(#env.history:view().entries, 2, 'the undo records nothing')
  expect.equal(env.history:redo().kind, 'applied', 'the redo applies once the client answers')
  env.close()
end)

test('a rounding client keeps undo and redo working, and the entry expects what it answered', function()
  local env = start()
  local panel, source = window(env, 8)
  resize(env, panel :: any, 1000, 700)
  answer(env, source, 996, 690)
  expect.equal(env.history:undo().kind, 'applied', 'the undo applies')
  expect.equal(source.requests[#source.requests].width, 800, 'the undo requests the earlier width')
  answer(env, source, 798, 594)
  expect.near(panel.width, 0.798, 1e-12, 'the undone panel follows the size the client answered')
  local before = change(env, 1)
  expect.equal(size(before), '798x594', 'the entry expects the size the undo settled on')
  expect.equal(env.history:redo().kind, 'applied', 'the redo applies to the rounded size')
  expect.equal(source.requests[#source.requests].width, 996, 'the redo requests the later size')
  answer(env, source, 996, 690)
  expect.equal(env.history:undo().kind, 'applied', 'the chain continues')
  answer(env, source, 798, 594)
  expect.equal(env.history:redo().kind, 'applied', 'and again')
  env.close()
end)

test('a new session on a waiting target records the waiting resize first', function()
  local env = start()
  local panel, source = window(env, 6)
  resize(env, panel :: any, 1000, 700)
  commit(env, source, 900, 650)
  expect.truthy(panel.resizing, 'a commit that does not answer leaves the resize waiting')
  local control = begin(env, panel :: any)
  expect.equal(#env.history:view().entries, 1, 'the waiting resize is recorded before the new session')
  local _, after = change(env, 1)
  expect.equal(size(after), '900x650', 'with the size the client committed so far')
  control:cancel 'user'
  env.close()
end)

test('a cancelled resize requests the start size again', function()
  local env = start()
  local panel, source = window(env, 7)
  local control = begin(env, panel :: any)
  control:propose { contentSize = { width = 1200, height = 900 } }
  control:cancel 'user'
  expect.equal(#source.requests, 2, 'the cancellation requests a size')
  expect.equal(source.requests[2].width, 800, 'the start width')
  expect.equal(source.requests[2].height, 600, 'the start height')
  answer(env, source, 800, 600)
  expect.falsy(panel.resizing, 'the client settles on the start size')
  expect.equal(env.drops, 0, 'a cancellation publishes no drop')
  env.close()
end)

test('a monitor mirror scales and refuses a content size', function()
  local env = start()
  local monitor = env.native.newMonitor 'mirror'
  monitor.logicalWidth, monitor.logicalHeight = 1920, 1080
  local panel = assert(env.panels.service):fromMonitor(assert(env.panels.context), monitor, { width = 1.92 })
  local service = assert(env.interaction.service)
  local target = assert(service:targetFor(panel :: any))
  expect.falsy(target.supports.contentSize, 'a mirror does not resize')
  expect.truthy(target.supports.scale, 'a mirror scales')
  local control = begin(env, panel :: any)
  expect.raises(function()
    control:propose { contentSize = { width = 1280, height = 720 } }
  end, 'content size is fixed', 'a content size proposal')
  local state = control:propose { scale = 3.84 }
  expect.equal(size(state :: any), '1920x1080', 'a scale keeps the content size')
  control:commit()
  expect.equal(env.drops, 1, 'a scale publishes its drop at once')
  env.close()
end)

return test
