-- Covers how frame changes end manipulation sessions: a recenter or an origin change cancels every live session with
-- the frame reason and reverts its target, and a replacement provider does so only when its frame differs.
local testing = require '@testing'
local menu = require '@lunette-contracts/menu'
local panels = require '@lunette-contracts/panels'
local frame = require '@lunette-contracts/frame'
local laser = require '@lunette-contracts/laser'
local drops = require '@lunette-contracts/drops'
local interaction = require '@lunette-contracts/interaction'
local store = require '@lunette-plugins/session/workspace-frame-store'
local vrUi = require '@testing/vr-ui'
local expect = testing.expect
local test = testing.suite()

local ID = 'workspace-frame/recenter'

local function entry(): { id: string, definition: any }
  return { id = 'workspace-frame', definition = require('../').definition }
end

test('a recenter cancels a live grab before pointing, reverts it, and leaves no held grip or cached aim', function()
  local native = testing.native()
  local controls = vrUi.hands(native)
  controls:pose('left', lovr.math.newMat4():translate(-2, 0, 0))
  controls:pose('right', lovr.math.newMat4())
  lovr.headset.getRecenterStatus = function(): string
    return 'available'
  end
  local calls = 0
  lovr.headset.recenter = function(): boolean
    calls += 1
    controls:tracked('left', false)
    controls:tracked('right', false)
    return true
  end
  local session = testing.boot({
    'frame',
    entry(),
    'menu',
    'theme',
    'panels',
    'drops',
    'focus',
    'interaction',
    'desktop/grab',
    -- The grab is beyond reach, so it follows the gain pipeline, which this case leaves out to move the panel exactly.
    {
      id = 'laser',
      definition = require('@lunette-plugins/input/laser').definition,
      config = { filter = { enabled = false }, gain = { enabled = false } },
    },
  }, { native = native })
  local panelService = session:observe(panels.capability)
  local start = lovr.math.newMat4():translate(0, 0, -2)
  local panel = panelService.service:fromWindow(panelService.context, native.newWindow(201), {
    pose = start,
    height = 1,
  })
  local dropped = 0
  local observedDrops = session:observe(drops.capability)
  observedDrops.service:onDropped(observedDrops.context, {
    run = function(): ()
      dropped += 1
    end,
  })
  local actions = session:observe(menu.capability).service
  local beams = session:observe(laser.capability)
  local attached = beams.service:attach(beams.context)
  local pointer = attached[2].pointer
  local invoked = false
  local menuTarget = {
    dead = false,
    grabbable = false,
    raycast = function(_: laser.Surface, origin: vector): (number?, number?, number?)
      if origin.x < -1 then
        return 0, 0, 1
      end
      return nil
    end,
    onPointer = function(_: laser.Surface, event: laser.PointerEvent): ()
      if event.kind == 'press' then
        invoked = true
        expect.equal(actions:invoke(ID).kind, 'invoked')
      end
    end,
  }
  local origins: { vector } = {}
  local probe = {
    dead = false,
    raycast = function(_: laser.Surface, origin: vector): nil
      origins[#origins + 1] = origin
      return nil
    end,
  }
  local frames = session:observe(frame.capability)
  frames.service:onUpdate(frames.context, {
    phase = 'pointing',
    run = function(_dt: number): ()
      beams.service:update { menuTarget, panel, probe }
    end,
  })
  session:update()
  controls:button('right', 'grip', true)
  session:update()
  expect.equal(pointer.session and pointer.session.target.surface, panel, 'the right laser holds a real panel')
  controls:pose('right', lovr.math.newMat4():translate(0.1, 0, 0))
  session:update()
  expect.near((panel.pose:getPosition()), 0.1, 1e-6, 'the grab moves the panel')
  controls:button('left', 'trigger', true)
  session:update()
  expect.truthy(invoked, 'the other hand invokes recenter from a pointing callback')
  expect.equal(calls, 0, 'the invoking frame finishes in the old frame')
  expect.equal(pointer.session and pointer.session.target.surface, panel, 'and the grab is still live')
  session:update()
  expect.equal(calls, 1)
  expect.equal(pointer.session, nil, 'the recenter ends the grab in the input phase, before pointing')
  expect.equal(dropped, 0, 'it cancels rather than commits')
  for index, value in { start:unpack(true) } do
    expect.near(({ panel.pose:unpack(true) })[index], value, 1e-6, 'the cancellation reverts the panel')
  end
  controls:pose('left', lovr.math.newMat4():translate(-1.99, 0, 0))
  controls:tracked('left', true)
  controls:pose('right', lovr.math.newMat4():translate(0.2, 0, 0))
  controls:tracked('right', true)
  table.clear(origins)
  session:update()
  expect.equal(#origins, 2, 'both freshly tracked hands contribute rays')
  expect.near(origins[1].x, -1.99, 1e-6, 'a held trigger does not restore the cached trigger-lock origin')
  expect.near(origins[2].x, 0.2, 1e-6, 'fresh tracking starts aim at the new origin, not the cached filter')
  expect.equal(pointer.session, nil, 'a held grip stays quarantined after tracking returns')
  controls:button('right', 'grip', false)
  session:update()
  controls:button('right', 'grip', true)
  session:update()
  expect.equal(pointer.session and pointer.session.target.surface, panel, 'an observed release permits a fresh grab')
  session:close()
end)

-- Boots the interaction provider beside the frame provider, and begins a session on a posed surface.
local function live(native: testing.Native): (testing.Session, { string }, () -> ())
  local session = testing.boot({ 'frame', entry(), 'menu', 'drops', 'focus', 'interaction' }, { native = native })
  local observed = session:observe(interaction.capability)
  local endings: { string } = {}
  local function begin(): ()
    local surface = {
      dead = false,
      pose = lovr.math.newMat4():translate(0, 1, -2),
      width = 1,
      height = 0.5,
      raycast = function(): nil
        return nil
      end,
      setPose = function(self: any, pose: Mat4): ()
        self.pose:set(pose)
      end,
    }
    local target = assert(observed.service:targetFor(surface :: any))
    local control = assert(observed.service:begin(observed.context, {
      target = target,
      onEnded = function(_control: interaction.SessionControl, ending: interaction.Ending): ()
        table.insert(endings, if ending.kind == 'cancel' then ending.reason else ending.kind)
      end,
    }))
    control:propose { pose = lovr.math.newMat4():translate(1, 1, -2) }
  end
  return session, endings, begin
end

test('an origin change made outside lunette cancels live sessions with the frame reason', function()
  local native = testing.native()
  local session, endings, begin = live(native)
  begin()
  assert(lovr.recenter)()
  expect.equal(table.concat(endings, ' '), 'frame', 'the session is cancelled for the frame')
  session:close()
end)

test('while no frame provider runs, an origin change the runtime reports still cancels live sessions', function()
  local native = testing.native()
  local session, endings, begin = live(native)
  session.instances['workspace-frame']:disable()
  begin()
  assert(lovr.recenter)()
  expect.equal(table.concat(endings, ' '), 'frame', 'the interaction provider cancels the session itself')
  session:close()
end)

test("the runtime's report of the provider's own recenter does not cancel a session begun after it", function()
  local native = testing.native()
  lovr.headset.getRecenterStatus = function(): string
    return 'available'
  end
  lovr.headset.recenter = function(): boolean
    return true
  end
  local session, endings, begin = live(native)
  local actions = assert(session:observe(menu.capability).service)
  expect.equal(actions:invoke(ID).kind, 'invoked')
  session:update()
  begin()
  local callback = assert(lovr.recenter)
  callback()
  expect.equal(#endings, 0, 'the late report of the recenter is not an outside change')
  callback()
  expect.equal(table.concat(endings, ' '), 'frame', 'a later report is')
  session:close()
end)

test('a replacement provider cancels live sessions only when its frame differs', function()
  local native = testing.native()
  local session, endings, begin = live(native)
  local provider = session.instances['workspace-frame']
  begin()
  provider:disable()
  provider:enable()
  expect.equal(#endings, 0, 'a provider that restores the same frame changes nothing')
  provider:disable()
  expect.equal(#endings, 0, 'an outage keeps the last frame and changes nothing')
  store.write(lovr.math.newMat4():translate(0.5, 0, 0.5), store.EYE_HEIGHT)
  provider:enable()
  expect.equal(table.concat(endings, ' '), 'frame', 'a provider with another frame cancels the session')
  session:close()
end)

return test
