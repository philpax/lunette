-- Boots the mouse pointer with the interaction and bindings services, a notifications stand-in that records what it is
-- told, and a test plugin that offers flat panels of each kind, posed in the default workspace frame, and records the
-- pointer events they receive. The head starts at the origin facing -Z.
local testing = require '@testing'
local adapter = require '@lunette-plugin/adapter'
local plugin = require '@lunette-plugin'
local accessibility = require '@lunette-contracts/accessibility'
local bindings = require '@lunette-contracts/bindings'
local interaction = require '@lunette-contracts/interaction'
local notifications = require '@lunette-contracts/notifications'
local surfaces = require '@lunette-contracts/surfaces'
local vrUi = require '@testing/vr-ui'
local mousePointer = require '@lunette-plugins/input/mouse-pointer'

local scene = {}

-- Radians that the cursor turns per count.
scene.TURN = 0.002

export type Panel = {
  kind: ('window' | 'monitor')?,
  source: any,
  name: string,
  dead: boolean,
  hidden: boolean?,
  locked: boolean?,
  grabbable: boolean?,
  pose: Mat4,
  width: number,
  height: number,
  contentWidth: number?,
  contentHeight: number?,
  curve: number?,
  curveAxis: number?,
  events: { string },
  raycast: (Panel, vector, vector) -> (number?, number?, number?),
  project: (Panel, vector, vector) -> (number?, number?, number?),
  sink: ((Panel) -> any)?,
  onPointer: (Panel, interaction.PointerEvent) -> (),
  setPose: (Panel, Mat4) -> (),
}

export type PanelOptions = {
  read kind: ('window' | 'monitor')?,
  -- The panel's centre, facing +Z.
  read at: vector,
  read width: number?,
  read height: number?,
  -- The content size, which sets the size of a pixel: logical pixels for a window or a mirror, a millimetre each by
  -- default, and layout units for a toolkit panel, its width by default.
  read contentWidth: number?,
}

export type Scene = {
  running: vrUi.Fixture,
  native: testing.Native,
  panels: { Panel },
  notified: { notifications.Notification },
  bindings: bindings.Service,
  interaction: interaction.Service,
  owner: plugin.Context,
}

export type Options = {
  -- The mouse pointer's configuration. It drives a headset session from the desktop window by default.
  -- Without a `speed` the cursor turns by `scene.TURN` per count, however fast the motion.
  read config: { [string]: any }?,
  -- Whether the user asked for less motion.
  read reducedMotion: boolean?,
}

-- Hits the plane in front of the panel, answering content units from the top-left and the distance.
local function hit(panel: Panel, origin: vector, direction: vector, bounded: boolean): (number?, number?, number?)
  if panel.dead or panel.hidden then
    return nil, nil, nil
  end
  local inverse = lovr.math.mat4(panel.pose):invert()
  local ox, oy, oz = inverse:mul(origin.x, origin.y, origin.z, 1)
  local dx, dy, dz = inverse:mul(direction.x, direction.y, direction.z, 0)
  if dz >= -1e-9 then
    return nil, nil, nil
  end
  local distance = -oz / dz
  if distance < 0 then
    return nil, nil, nil
  end
  local x, y = ox + dx * distance, oy + dy * distance
  local u, v = x / panel.width + 0.5, 0.5 - y / panel.height
  if bounded and (u < 0 or u > 1 or v < 0 or v > 1) then
    return nil, nil, nil
  end
  return u * (panel.contentWidth or panel.width), v * (panel.contentHeight or panel.height), distance
end

function scene.boot(options: Options?): Scene
  local given: Options = options or {}
  local config = table.clone(given.config or { headset = true })
  config.speed = config.speed or { slow = scene.TURN, fast = scene.TURN }
  local native = testing.native()
  native.events.headPose:set(lovr.math.newMat4())
  local result: Scene = { native = native, panels = {}, notified = {} } :: any
  local running = vrUi.boot({
    'theme',
    'frame',
    'surfaces',
    'drops',
    'focus',
    'bindings',
    'interaction',
    'desktop/grab',
    {
      id = 'testing/notifications',
      definition = adapter.define {
        name = 'testing/notifications',
        provides = { notifications.capability },
        init = function(_context: adapter.Context, _settings: {}, provide: adapter.Publisher)
          provide:provide(
            notifications.capability,
            {
              notify = function(_self: any, _owner: any, notification: notifications.Notification): any
                table.insert(result.notified, notification)
                return { dead = false, dismiss = function() end }
              end,
            } :: any
          )
        end,
      },
    },
    {
      id = 'testing/panels',
      definition = adapter.define {
        name = 'testing/panels',
        requires = { surfaces.capability, bindings.capability, interaction.capability },
        init = function(context: adapter.Context)
          result.owner = context :: any
          result.bindings = context:require(bindings.capability)
          result.interaction = context:require(interaction.capability)
          local service: surfaces.Service = context:require(surfaces.capability)
          service:offer(context, {
            name = 'testing/panels',
            list = function(): { any }
              return result.panels
            end,
          })
        end,
      },
    },
    {
      id = 'testing/accessibility',
      definition = adapter.define {
        name = 'testing/accessibility',
        provides = { accessibility.capability },
        init = function(_context: adapter.Context, _settings: {}, provide: adapter.Publisher)
          local settings = table.clone(accessibility.DEFAULTS) :: any
          settings.reducedMotion = given.reducedMotion == true
          provide:provide(
            accessibility.capability,
            {
              settings = {
                get = function(): any
                  return settings
                end,
              },
            } :: any
          )
        end,
      },
    },
    {
      id = 'desktop/mouse-pointer',
      definition = mousePointer.definition,
      config = config,
    },
  }, { native = native })
  result.running = running
  return result
end

local nextWindow = 100

-- Offers a panel, whose pixels are millimetres unless the content width says otherwise.
function scene.panel(state: Scene, name: string, options: PanelOptions): Panel
  local width, height = options.width or 1, options.height or 0.5
  local content = options.contentWidth or if options.kind then width * 1000 else width
  local panel: Panel = {
    kind = options.kind,
    name = name,
    dead = false,
    grabbable = true,
    pose = lovr.math.newMat4():translate(options.at),
    width = width,
    height = height,
    contentWidth = content,
    contentHeight = content * height / width,
    events = {},
  } :: any
  if options.kind == 'window' then
    nextWindow += 1
    panel.source = state.native.newWindow(nextWindow)
  elseif options.kind == 'monitor' then
    panel.source = state.native.newMonitor(name)
  end
  function panel.raycast(self: Panel, origin: vector, direction: vector): (number?, number?, number?)
    return hit(self, origin, direction, true)
  end
  function panel.project(self: Panel, origin: vector, direction: vector): (number?, number?, number?)
    return hit(self, origin, direction, false)
  end
  if options.kind then
    function panel.sink(self: Panel): any
      return if self.locked then nil else self.source.sink
    end
  end
  function panel.onPointer(self: Panel, event: interaction.PointerEvent): ()
    table.insert(self.events, event.kind)
  end
  function panel.setPose(self: Panel, pose: Mat4): ()
    self.pose:set(pose)
  end
  table.insert(state.panels, panel)
  return panel
end

function scene.frame(state: Scene, dt: number?): ()
  table.clear(state.native.events.draw)
  state.running:step(dt)
  state.running:draw()
end

-- The cursor's draw calls this frame: the outline, then the cursor.
function scene.spheres(state: Scene): { testing.DrawCall }
  local found: { testing.DrawCall } = {}
  for _, call in state.native.events.draw do
    if call[1] == 'sphere' then
      table.insert(found, call)
    end
  end
  return found
end

-- Where the cursor draws, or nil when it draws none.
function scene.cursor(state: Scene): vector?
  local found = scene.spheres(state)
  local last = found[#found]
  if not last then
    return nil
  end
  return vector.pack(last[2] :: number, last[3] :: number, last[4] :: number)
end

-- The mouse's own seat, which the plugin makes at the first mouse movement, or nil before it.
function scene.seat(state: Scene): testing.Seat?
  for _, seat in state.native.events.seats do
    if seat.name == 'mouse' then
      return seat
    end
  end
  return nil
end

-- The head's pose in runtime space.
function scene.head(state: Scene, pose: Mat4): ()
  state.native.events.headPose:set(pose)
end

-- A mouse movement through host input capture, which reports positions as motion summed since capture started.
function scene.capture(state: Scene): ()
  state.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
end

function scene.move(state: Scene, dx: number, dy: number, source: ('window' | 'capture')?): ()
  if source == 'capture' then
    -- The summed position lies far from the movement, so only the movement can explain where the cursor goes.
    state.native.captureMouse { kind = 'move', x = 5000 + dx, y = -3000 + dy, dx = dx, dy = dy }
  else
    lovr.mousemoved(400, 300, dx, dy)
  end
end

-- The calls the native fake recorded on sinks with this name, such as `moveRelative` or `key`.
function scene.calls(state: Scene, name: string): { { any } }
  local found: { { any } } = {}
  for _, call in state.native.events.input do
    if call[1] == name then
      table.insert(found, call)
    end
  end
  return found
end

function scene.close(state: Scene): ()
  state.running:close()
end

return scene
