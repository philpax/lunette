local testing = require '@testing'
local expect = testing.expect
local lunette = require '@lunette'
local focusContract = require '@lunette-contracts/focus'
local interaction = require '@lunette-contracts/interaction'
local keyboardContract = require '@lunette-contracts/keyboard'
local keys = require '@lunette-contracts/keys'
local uiHost = require '@lunette-contracts/ui-host'
local virtualKeyboard = require '@testing/virtual-keyboard'
local vrUi = require '@testing/vr-ui'
local keyboard = require '../'

local test = testing.suite()
local codes = keys.CODES

type Received = { keys: { focusContract.KeyEvent }, texts: { string } }
type Environment = {
  running: vrUi.Fixture,
  session: testing.Session,
  service: keyboardContract.Service,
  owner: focusContract.Owner,
  focus: focusContract.Service,
  focusOwner: focusContract.Owner,
  host: uiHost.Service,
  hostOwner: focusContract.Owner,
  board: keyboardContract.Keyboard,
  hides: number,
}

local function start(config: keyboard.Config?): Environment
  local running = vrUi.boot {
    'frame',
    'theme',
    'surfaces',
    'drops',
    'focus',
    'interaction',
    {
      id = 'laser',
      definition = require('@lunette-plugins/input/laser').definition,
      config = { aim = { enabled = false }, triggerLock = { enabled = false } },
    },
    'ui-host',
    'ui-standard',
    { id = 'keyboard', definition = keyboard.define(config or {}) },
    'desktop/pointing',
  }
  local session = assert(running.session)
  local observed = session:observe(keyboardContract.capability)
  local focus = session:observe(focusContract.capability)
  local host = session:observe(uiHost.capability)
  local env: Environment = {
    running = running,
    session = session,
    service = observed.service,
    owner = observed.context,
    focus = focus.service,
    focusOwner = focus.context,
    host = host.service,
    hostOwner = host.context,
    hides = 0,
  } :: any
  env.board = env.service:new(env.owner, {
    onHide = function(): ()
      env.hides += 1
    end,
  })
  env.board.panel:setPose(lovr.math.newMat4():translate(0, 1.5, -1))
  env.board:setVisible(true)
  running:tracked('left', true)
  running:step()
  return env
end

local function receiver(env: Environment, accepts: boolean): (focusContract.TargetHandle, Received)
  local received: Received = { keys = {}, texts = {} }
  local target = env.focus:register(env.focusOwner, {
    kind = 'local',
    wantsKeyboard = true,
    receiver = {
      key = function(event: focusContract.KeyEvent): boolean
        received.keys[#received.keys + 1] = event
        return accepts
      end,
      text = function(text: string): boolean
        received.texts[#received.texts + 1] = text
        return accepts
      end,
    },
  })
  target:focus()
  return target, received
end

local function click(env: Environment, wanted: number | string): ()
  virtualKeyboard.click(env.running, env.board.panel, wanted)
end

local function held(received: Received): string
  return table.concat(received.keys[#received.keys].modifiers, '+')
end

-- The codes received, in order.
local function typed(received: Received): string
  local list: { string } = {}
  for index, event in received.keys do
    list[index] = tostring(event.code)
  end
  return table.concat(list, ',')
end

test('a ray press types the key once into the focused receiver, which keeps the focus', function()
  local env = start()
  local target, received = receiver(env, true)
  local node = virtualKeyboard.key(env.board.panel, 'h')
  local aim = { pose = node:pose(), width = 1, height = 1, logicalWidth = 1, logicalHeight = 1, visible = true }
  env.running:aim(aim, 0.5, 0.5, 'left')
  env.running:step()
  expect.truthy(node.state.hovered, 'the ray hovers the key')
  expect.equal(#received.keys, 0, 'hovering types nothing')
  env.running:button('left', 'trigger', true)
  env.running:step()
  expect.equal(typed(received), tostring(codes.h), 'the press types')
  expect.truthy(node.state.pressed, 'the key is pressed in')
  env.running:step()
  env.running:step()
  expect.equal(#received.keys, 1, 'a held press types once')
  env.running:button('left', 'trigger', false)
  env.running:step()
  expect.equal(#received.keys, 1, 'the release types nothing')
  expect.equal(#received.texts, 0, 'a key is not text input')
  expect.equal(env.focus:focused(), target, 'the receiver keeps the focus')
  env.running:close()
end)

test('a fingertip pushed into a key types it once', function()
  local env = start()
  local _, received = receiver(env, true)
  env.running:tracked('left', false)
  local panel = env.board.panel
  local bounds = virtualKeyboard.key(panel, 'h'):panelBounds()
  local width, height = panel:size()
  local joint = { 0, 0, 0, 0.005, 1, 0, 0, 0 }
  local headset = lovr.headset :: any
  headset.getSkeleton = function(device: string): { { number } }?
    return if device == 'hand/right' then table.create(26, joint) else nil
  end
  env.running:tracked('right', true)
  for _, depth in { 0.06, 0.03, 0.015, 0.008, 0.003, 0, -0.003, 0.004, 0.02, 0.06 } do
    env.running.native.events.pokePoses['hand/right/poke'] = vector.pack(
      panel:pose():mul(bounds.x + bounds.width / 2 - width / 2, height / 2 - bounds.y - bounds.height / 2, depth)
    )
    env.running:step()
  end
  headset.getSkeleton = nil
  expect.equal(typed(received), tostring(codes.h), 'the push types one key')
  env.running:close()
end)

test('tracking loss during a press types nothing more', function()
  local env = start()
  local _, received = receiver(env, true)
  local node = virtualKeyboard.key(env.board.panel, 'h')
  env.running:aim(
    { pose = node:pose(), width = 1, height = 1, logicalWidth = 1, logicalHeight = 1, visible = true },
    0.5,
    0.5,
    'left'
  )
  env.running:step()
  env.running:button('left', 'trigger', true)
  env.running:step()
  env.running:tracked('left', false)
  env.running:step()
  env.running:tracked('left', true)
  env.running:step()
  expect.equal(#received.keys, 1, 'a held trigger does not type again when tracking returns')
  env.running:close()
end)

test('the default board reaches a terminal through its base and Fn layers', function()
  local env = start()
  local _, received = receiver(env, true)
  local panel = env.board.panel
  click(env, 'escape')
  click(env, 'up')
  click(env, 'delete')
  click(env, 'fn')
  expect.truthy(virtualKeyboard.key(panel, 'fn').props.held, 'the Fn key stays lit while its layer shows')
  expect.equal(virtualKeyboard.find(panel, 'escape'), nil, 'the Fn layer replaces Escape')
  click(env, 'grave')
  click(env, 'f5')
  click(env, 'home')
  click(env, 'fn')
  expect.falsy(virtualKeyboard.key(panel, 'fn').props.held, 'a second press leaves the layer')
  click(env, 'escape')
  local wanted = { codes.escape, codes.up, codes.delete, codes.grave, codes.f5, codes.home, codes.escape }
  expect.equal(typed(received), table.concat(wanted, ','), 'the keys sent')
  env.running:close()
end)

test('Shift latches for one key, Caps Lock stays, and legends follow both', function()
  local env = start()
  local _, received = receiver(env, false)
  local panel = env.board.panel
  click(env, 'leftShift')
  expect.truthy(virtualKeyboard.key(panel, 'leftShift').props.held, 'a latched modifier is lit')
  expect.truthy(virtualKeyboard.key(panel, 'rightShift').props.held, 'on both of its keys')
  click(env, 'capsLock')
  click(env, 'a')
  expect.equal(held(received), 'shift+capsLock', 'both modifiers apply')
  click(env, 'a')
  expect.equal(held(received), 'capsLock', 'a refused key still consumes the latch, and the lock stays')
  click(env, 'capsLock')
  click(env, 'a')
  expect.equal(held(received), '', 'a second press unlocks')
  env.running:close()
end)

test('legends come from the receiver keymap, and command modifiers do not change them', function()
  local env = start()
  local seat = lunette.newSeat { name = 'keyboard-test' }
  local target = env.focus:register(env.focusOwner, {
    kind = 'local',
    wantsKeyboard = true,
    keymapSeat = seat,
    receiver = {
      key = function(): boolean
        return true
      end,
      text = function(): boolean
        return true
      end,
    },
  })
  target:focus()
  env.running:step()
  local panel = env.board.panel
  local q = virtualKeyboard.key(panel, codes.q)
  expect.equal(q.props.legend, 'q', 'the legend')
  click(env, 'leftShift')
  expect.equal(q.props.legend, 'Q', 'Shift changes it')
  click(env, 'leftShift')
  local asked: { string } = {}
  local characterFor = (seat :: any).characterFor;
  (seat :: any).characterFor = function(self: any, code: number, modifiers: { string }?): string?
    asked[#asked + 1] = table.concat(modifiers or {}, '+')
    return characterFor(self, code, modifiers)
  end
  click(env, 'leftCtrl')
  expect.truthy(#asked > 0, 'the legends are read again')
  for _, modifiers in asked do
    expect.equal(modifiers, '', 'Control is not part of a legend')
  end
  target:destroy()
  seat:destroy()
  env.running:close()
end)

test('a keyboard shown before the session has a seat gains its legends when one appears', function()
  local env = start()
  local native = lunette :: any
  local existing = native.seats
  local live: { lunette.Seat } = {}
  native.seats = function(): { lunette.Seat }
    return live
  end
  local board = env.service:new(env.owner, { name = 'early' })
  board:setVisible(true)
  env.running:step()
  local q = virtualKeyboard.key(board.panel, codes.q)
  expect.equal(q.props.legend, '', 'no seat gives no legend')
  local seat = lunette.newSeat { name = 'late' }
  live = { seat }
  env.running:step()
  expect.equal(q.props.legend, 'q', 'the legend arrives without showing the keyboard again')
  native.seats = existing
  seat:destroy()
  env.running:close()
end)

test('a focus change and hiding both release modifiers', function()
  local env = start()
  receiver(env, true)
  click(env, 'leftShift')
  click(env, 'capsLock')
  local _, second = receiver(env, true)
  click(env, 'a')
  expect.equal(held(second), '', 'modifiers do not carry to another receiver')
  click(env, 'capsLock')
  env.board:setVisible(false)
  env.running:step()
  env.board:setVisible(true)
  env.running:step()
  click(env, 'a')
  expect.equal(held(second), '', 'or past hiding')
  env.running:close()
end)

test('action keys type text, send chords, and ask to hide, and Close asks too', function()
  local env = start {
    rows = {
      {
        { action = { kind = 'text', text = 'hi' } },
        { action = { kind = 'chord', code = codes.t, modifiers = { 'control', 'alt' } }, label = 'term' },
        { action = { kind = 'hide' } },
        { action = { kind = 'custom', name = 'wave' } },
        { code = codes.leftShift, label = 'shift' },
      },
    },
  }
  local _, received = receiver(env, true)
  click(env, 'hi')
  expect.equal(received.texts[1], 'hi', 'a text key types its text')
  click(env, 'shift')
  click(env, 'term')
  expect.equal(typed(received), tostring(codes.t), 'a chord sends its key')
  expect.equal(held(received), 'control+alt', 'with its own modifiers')
  click(env, 'hide')
  expect.equal(env.hides, 1, 'a hide key asks the owner')
  expect.truthy(env.board.visible, 'which decides whether to hide')
  click(env, 'wave')
  expect.equal(#received.keys + #received.texts, 2, 'a custom key sends nothing by itself')
  local close = assert(env.board.panel:find 'header/band/close')
  env.running:click(
    { pose = close:pose(), width = 1, height = 1, logicalWidth = 1, logicalHeight = 1, visible = true },
    0.5,
    0.5,
    'left'
  )
  expect.equal(env.hides, 2, 'Close asks the owner')
  env.running:close()
end)

test('an override of the key kind handles custom keys and keeps the rest', function()
  local env = start {
    rows = { { { action = { kind = 'custom', name = 'wave' } }, { code = codes.y, label = 'y' } } },
  }
  local _, received = receiver(env, true)
  local waves: { string } = {}
  env.host:overrideKind(env.hostOwner, 'keyboard/key', {
    name = 'keyboard/key',
    event = function(node: uiHost.Node, event: uiHost.Event, base: (uiHost.Node, uiHost.Event) -> ()): ()
      local action = node.props.action
      if event.kind == 'press' and action and action.kind == 'custom' then
        waves[#waves + 1] = action.name
      else
        base(node, event)
      end
    end,
  })
  env.running:step()
  click(env, 'wave')
  click(env, 'y')
  expect.equal(table.concat(waves, ','), 'wave', 'the override receives the custom key')
  expect.equal(typed(received), tostring(codes.y), 'and other keys still type')
  env.running:close()
end)

test('a two-handed resize scales the board and its keys stay under the ray', function()
  local env = start()
  local _, received = receiver(env, true)
  local surface: any = nil
  for _, candidate in env.session:observe(require('@lunette-contracts/surfaces').capability).service:all() do
    surface = candidate
  end
  local width = surface.width
  surface:setSize(width * 2)
  env.running:step()
  expect.near(surface.width, width * 2, 1e-6, 'the board doubles')
  click(env, 'm')
  expect.equal(typed(received), tostring(codes.m), 'a key on the larger board types')
  env.running:close()
end)

test('a keyboard ends with its owner or its destruction, and is then inert', function()
  local env = start()
  local board = env.board
  expect.equal(#env.service:inspect().registrations, 1, 'the keyboard is inspected')
  expect.truthy(board:destroy(), 'destroy releases it')
  expect.falsy(board:destroy(), 'once')
  board:setVisible(true)
  expect.truthy(board.dead and board.panel.dead and not board.visible, 'the panel goes with it')
  expect.equal(#env.service:inspect().registrations, 0, 'nothing remains registered')
  expect.falsy(env.service:new(env.owner).dead, 'its name is free again')
  env.running:close()
end)

return test
