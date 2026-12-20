-- A keyboard on a booted desktop, the receivers it types into, and the keys it presses.
local testing = require '@testing'
local focusContract = require '@lunette-contracts/focus'
local keyboardContract = require '@lunette-contracts/keyboard'
local uiHost = require '@lunette-contracts/ui-host'
local virtualKeyboard = require '@testing/virtual-keyboard'
local vrUi = require '@testing/vr-ui'
local keyboard = require '../../'

local board = {}

export type Received = { keys: { focusContract.KeyEvent }, texts: { string } }
export type Environment = {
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
  -- What the keyboard saved, in order.
  saves: { { [string]: unknown } },
}

-- A configuration with one arrangement of the rows.
function board.only(rows: { keyboard.KeyRow }): keyboard.Config
  return { arrangements = { { name = 'Only', rows = rows } } }
end

function board.start(config: keyboard.Config?): Environment
  local saves: { { [string]: unknown } } = {}
  local running = vrUi.boot({
    'frame',
    'theme',
    'surfaces',
    'drops',
    'focus',
    'interaction',
    {
      id = 'laser',
      definition = require('@lunette-plugins/input/laser').definition,
      config = { filter = { enabled = false }, gain = { enabled = false }, triggerLock = { enabled = false } },
    },
    'ui-host',
    'ui-standard',
    { id = 'keyboard', definition = keyboard.define(config or {}) },
    'desktop/pointing',
  }, {
    save = function(_instance: string, changes: { [string]: unknown }): ()
      saves[#saves + 1] = changes
    end,
  })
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
    saves = saves,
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

function board.receiver(env: Environment, accepts: boolean): (focusContract.TargetHandle, Received)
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

function board.click(env: Environment, wanted: number | string): ()
  virtualKeyboard.click(env.running, env.board.panel, wanted)
end

-- Clicks the node at a path in the keyboard's panel.
function board.press(env: Environment, path: string): ()
  local node = assert(env.board.panel:find(path), `the keyboard has no node at {path}`)
  env.running:click(
    { pose = node:pose(), width = 1, height = 1, logicalWidth = 1, logicalHeight = 1, visible = true },
    0.5,
    0.5,
    'left'
  )
  env.running:step()
end

-- Opens the arrangement dropdown in the header and chooses the named arrangement.
function board.arrange(env: Environment, name: string): ()
  board.press(env, 'header/band/arrangement/trigger')
  board.press(env, 'header/band/arrangement/menu/' .. uiHost.keyOf(name))
end

function board.held(received: Received): string
  return table.concat(received.keys[#received.keys].modifiers, '+')
end

-- The codes received, in order.
function board.typed(received: Received): string
  local list: { string } = {}
  for index, event in received.keys do
    list[index] = tostring(event.code)
  end
  return table.concat(list, ',')
end

return board
