-- Boots the inspector beside a window panel with its titlebar under fake XR, in a workspace frame that the test
-- chooses, and drives the Transform section of the window's Settings popup by controller and virtual keyboard.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local panelsContract = require '@lunette-contracts/panels'
local interaction = require '@lunette-contracts/interaction'
local selectionContract = require '@lunette-contracts/selection'
local history = require '@lunette-contracts/history'
local focus = require '@lunette-contracts/focus'
local keys = require '@lunette-contracts/keys'
local vrUi = require '@testing/vr-ui'
local hostFixture = require '@testing/ui-host'
local store = require '@lunette-plugins/session/workspace-frame-store'
local inspector = require '../../'

export type Options = {
  -- The workspace frame the panels are posed in, as the last persisted frame. The default frame is the identity.
  read frame: Mat4?,
  -- Entries started after the inspector, such as `desktop/snapping` or `desktop/gizmo`.
  read entries: { testing.Entry }?,
  -- The window's pose in the workspace frame.
  read pose: Mat4?,
  -- Mirrors a monitor named 'screen-a' as well, whose content size is fixed.
  read monitor: boolean?,
}

export type Fixture = {
  running: vrUi.Fixture,
  native: testing.Native,
  frame: Mat4,
  host: uiHost.Service,
  registry: panelsContract.Service,
  owner: testing.Context,
  service: interaction.Service,
  -- The interaction provider's own context, which may begin sessions as an owner that depends on it.
  interactionOwner: testing.Context,
  selection: selectionContract.Service,
  history: history.Service,
  -- A window of 800 by 600 logical pixels, 0.8 m wide.
  window: panelsContract.Panel,
  source: testing.Window,
  -- The live node at a key path under the Transform section, or under the titlebar's header band for a path that
  -- starts with a slash.
  node: (Fixture, string) -> uiHost.Node?,
  -- Presses the node at the path with the right controller and lets a frame pass.
  click: (Fixture, string) -> (),
  -- Opens the window's Settings popup with its gear.
  open: (Fixture) -> (),
  -- Presses outside the popup, which closes it.
  dismiss: (Fixture) -> (),
  -- Focuses the entry of a field, replaces its text through the virtual keyboard, and submits it.
  enter: (Fixture, string, string) -> (),
  -- The text an entry shows.
  shown: (Fixture, string) -> string,
  close: (Fixture) -> (),
}

local fixture = {}

fixture.WINDOW = 'desktop/decorations/window/7'
fixture.SETTINGS = `{fixture.WINDOW}:header/band/settings`
fixture.SECTION = `{fixture.SETTINGS}/popup/sections/{uiHost.keyOf 'desktop/inspector/section'}/transform`
fixture.MONITOR = 'desktop/decorations/monitor/screen-a'

-- The key path of a field's entry under the section, such as 'position/fields/x'.
fixture.ENTRIES = table.freeze {
  x = 'position/fields/x',
  y = 'position/fields/y',
  z = 'position/fields/z',
  yaw = 'orientation/fields/yaw',
  pitch = 'orientation/fields/pitch',
  roll = 'orientation/fields/roll',
  width = 'size/fields/width',
  factor = 'size/fields/factor',
  contentWidth = 'content/fields/contentWidth',
  contentHeight = 'content/fields/contentHeight',
  density = 'content/density/density',
}

function fixture.new(options: Options?): Fixture
  local native = testing.native()
  if options and options.monitor then
    native.events.monitors = { native.newMonitor 'screen-a' }
  end
  local frame = lovr.math.newMat4(options and options.frame or lovr.math.mat4())
  if options and options.frame then
    store.write(frame, store.EYE_HEIGHT)
  end
  local entries: { testing.Entry } = {
    'frame',
    'surfaces',
    'drops',
    'focus',
    'interaction',
    'theme',
    'laser',
    'keyboard',
    'desktop/pointing',
    'panels',
    'ui-host',
    'ui-standard',
    'menu',
    'history',
    'selection',
    'desktop/render',
    'desktop/decorations',
    { id = 'desktop/inspector', definition = inspector.definition, config = {} },
  }
  if options and options.monitor then
    table.insert(entries, 'desktop/monitors')
  end
  for _, entry in options and options.entries or {} do
    table.insert(entries, entry)
  end
  local running = vrUi.boot(entries, { native = native })
  local session = assert(running.session)
  local registry = session:observe(panelsContract.capability)
  local self = {} :: Fixture
  self.running = running
  self.native = native
  self.frame = frame
  self.host = assert(session:observe(uiHost.capability).service)
  self.registry = assert(registry.service)
  self.owner = assert(registry.context)
  local observedInteraction = session:observe(interaction.capability)
  self.service = assert(observedInteraction.service)
  self.interactionOwner = assert(observedInteraction.context)
  self.selection = assert(session:observe(selectionContract.capability).service)
  self.history = assert(session:observe(history.capability).service)
  local source = native.newWindow(7)
  source.width, source.height = 800, 600
  self.source = source
  self.window = self.registry:fromWindow(self.owner, source, {
    pose = options and options.pose or lovr.math.newMat4():translate(0, 1.4, -1.2),
    width = 0.8,
  })
  running:step()
  running:step()
  local observed = session:observe(focus.capability)
  local keyboard = assert(observed.service):newSource(assert(observed.context), { mode = 'virtual' })

  self.node = function(env: Fixture, path: string): uiHost.Node?
    if string.sub(path, 1, 1) == '/' then
      return env.host:find(`{fixture.WINDOW}:header/band{path}`)
    end
    return env.host:find(`{fixture.SECTION}/{path}`)
  end
  self.click = function(env: Fixture, path: string): ()
    local node = assert(env:node(path), `no node at {path}`)
    local geometry = hostFixture.nodeGeometry(node)
    geometry.pose = lovr.math.newMat4(env.frame):mul(geometry.pose)
    env.running:click(geometry, 0.5, 0.5)
    env.running:step()
  end
  self.open = function(env: Fixture): ()
    env:click '/settings/gear'
    env.running:step()
    assert(env:node 'title', 'the popup shows the Transform section')
  end
  self.dismiss = function(env: Fixture): ()
    -- The window's content lies outside the popup and its opener.
    local geometry = {
      pose = lovr.math.newMat4(env.frame):mul(env.window.pose),
      width = env.window.width,
      height = env.window.height,
      logicalWidth = 800,
      logicalHeight = 600,
      visible = true,
    }
    env.running:click(geometry, 400, 150)
    env.running:step()
  end
  self.enter = function(env: Fixture, field: string, text: string): ()
    local path = assert((fixture.ENTRIES :: any)[field], `no entry for {field}`)
    env:click(path)
    -- The press puts the caret under the ray, so the erasing starts from the end.
    keyboard:key { code = keys.CODES['end'] }
    for _ = 1, 16 do
      keyboard:key { code = keys.CODES.backspace }
    end
    keyboard:text(text)
    keyboard:key { code = keys.CODES.enter }
    env.running:step()
  end
  self.shown = function(env: Fixture, field: string): string
    local path = assert((fixture.ENTRIES :: any)[field], `no entry for {field}`)
    return assert(env:node(path), `no entry at {path}`).props.value
  end
  self.close = function(env: Fixture): ()
    env.running:close()
  end
  return self
end

-- The window's pose in runtime space, which the workspace frame carries.
function fixture.runtimePose(env: Fixture): Mat4
  return lovr.math.newMat4(env.frame):mul(env.window.pose)
end

return fixture
