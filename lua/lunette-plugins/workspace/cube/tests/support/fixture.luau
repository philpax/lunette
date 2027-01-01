-- Starts the cube switcher with the services that it uses under fake XR, with the head 1.5 metres up and facing -Z, and
-- drives it with keys, a mouse, a controller, a pinching hand, and a fingertip. What the switcher shows is read from what
-- it draws.
local testing = require '@testing'
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local frame = require '@lunette-contracts/frame'
local grid = require '@lunette-contracts/workspace-grid'
local interaction = require '@lunette-contracts/interaction'
local panels = require '@lunette-contracts/panels'
local surfaces = require '@lunette-contracts/surfaces'
local workspaces = require '@lunette-contracts/workspaces'
local vrUi = require '@testing/vr-ui'
local cube = require '../../'

export type Options = {
  read config: cube.Config?,
  -- Entries started after the switcher, such as the slide.
  read entries: { testing.Entry }?,
}

export type Fixture = {
  controls: vrUi.Fixture,
  session: testing.Session,
  native: testing.Native,
  ws: workspaces.Service,
  grid: grid.Service,
  registry: testing.Observed<panels.Service>,
  interaction: testing.Observed<interaction.Service>,
  offered: surfaces.Service,
  -- The keys that reached the delivery phase, which the focused application receives.
  delivered: { string },
  run: (Fixture, number?) -> (),
  press: (Fixture, { KeyCode }) -> (),
  -- Opens or closes the switcher with its chord.
  toggle: (Fixture) -> (),
  -- What a choice at the cursor does, or nil while the switcher is closed.
  status: (Fixture) -> string?,
  -- The runtime-space middle of the tile at an offset from the middle of the volume.
  tile: (Fixture, vector) -> vector,
  window: (Fixture, number, Mat4?) -> panels.WindowPanel,
  mouse: (Fixture) -> interaction.Pointer,
  -- Points a mouse from the head through a point, with the primary button held or not and a turn of the wheel.
  point: (Fixture, interaction.Pointer, vector, boolean, number?) -> (),
  -- Points the right controller, or the right hand's pinch ray, from beside the head through a point.
  aim: (Fixture, vector) -> (),
  -- Whether anything still holds the keys or drives a session.
  captured: (Fixture) -> boolean,
  close: (Fixture) -> (),
}

local fixture = {}

fixture.HEAD = vector.pack(0, 1.5, 0)
-- The switcher's defaults, which place its middle and its tiles.
fixture.MIDDLE = vector.pack(0, 1.4, -0.75)
fixture.PITCH = 0.185
-- Where the right hand is. A ray from here passes the thinned tiles in front of the cursor's as the eye does.
fixture.HAND = vector.pack(0.05, 1.5, -0.05)

function fixture.named(ws: workspaces.Service, name: string): workspaces.Id
  for _, workspace in ws:list() do
    if workspace.name == name then
      return workspace.id
    end
  end
  error('missing workspace ' .. name)
end

function fixture.new(options: Options?): Fixture
  local native = testing.native()
  native.events.headPose:set(lovr.math.newMat4():translate(fixture.HEAD))
  local seat = lunette.newSeat { name = 'cube' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  local entries: { testing.Entry } = {
    'frame',
    'theme',
    'surfaces',
    'panels',
    'drops',
    'focus',
    'bindings',
    'interaction',
    'laser',
    'menu',
    'accessibility',
    'desktop/render',
    'desktop/pointing',
    {
      id = 'desktop/workspaces',
      config = { names = { 'Main', 'Web' } },
      definition = require('@lunette-plugins/workspace/service').definition,
    },
    'desktop/workspace-grid',
    { id = 'desktop/workspace-cube', definition = cube.definition, config = options and options.config },
  }
  for _, entry in options and options.entries or {} do
    table.insert(entries, entry)
  end
  local controls = vrUi.boot(entries, { native = native })
  local session = assert(controls.session)
  local self = {} :: Fixture
  self.controls, self.session, self.native = controls, session, native
  self.ws = assert(session:observe(workspaces.capability).service)
  self.grid = assert(session:observe(grid.capability).service)
  self.registry = session:observe(panels.capability)
  self.interaction = session:observe(interaction.capability)
  self.offered = assert(session:observe(surfaces.capability).service)
  self.delivered = {}
  session:use(plugin.consumer<<{}, {}>>({
    name = 'testing/cube-delivery',
    requires = { frame.capability },
    init = function(context: plugin.Context, _settings: {}): ()
      local frames: frame.Service = context:require(frame.capability)
      frames:onKey(context, {
        phase = 'delivery',
        run = function(event: frame.HostKeyEvent): boolean?
          table.insert(self.delivered, event.key)
          return nil
        end,
      })
    end,
  }).definition)
  self.run = function(env: Fixture, count: number?): ()
    for _ = 1, count or 1 do
      env.controls:step(1 / 72)
    end
  end
  self.press = function(env: Fixture, keys: { KeyCode }): ()
    for _, key in keys do
      env.native.events.held[key] = true
      lovr.keypressed(key, 0, false)
    end
    for index = #keys, 1, -1 do
      env.native.events.held[keys[index]] = nil
      lovr.keyreleased(keys[index], 0)
    end
    env:run()
  end
  self.toggle = function(env: Fixture): ()
    env:press { 'lgui', 'o' }
  end
  self.status = function(env: Fixture): string?
    table.clear(env.native.events.draw)
    env.controls:draw()
    for _, call in env.native.events.draw do
      local text = call[2]
      if
        call[1] == 'text'
        and type(text) == 'string'
        and (
          text == 'New workspace'
          or string.find(text, '^Stay in ')
          or string.find(text, '^Switch to ')
          or string.find(text, '^Send ')
          or string.find(text, '^Leave ')
        )
      then
        return text
      end
    end
    return nil
  end
  self.tile = function(_env: Fixture, offset: vector): vector
    return fixture.MIDDLE + offset * fixture.PITCH
  end
  self.window = function(env: Fixture, id: number, pose: Mat4?): panels.WindowPanel
    local source = env.native.newWindow(id)
    source.width, source.height = 800, 600
    local panel = assert(env.registry.service):fromWindow(assert(env.registry.context), source, {
      pose = pose or lovr.math.newMat4():translate(0, 1.5, -1.2),
      width = 0.8,
    })
    env:run()
    return panel
  end
  self.mouse = function(env: Fixture): interaction.Pointer
    return assert(env.interaction.service):newPointer(assert(env.interaction.context), { kind = 'mouse' })
  end
  self.point = function(env: Fixture, pointer: interaction.Pointer, point: vector, held: boolean, notches: number?): ()
    local dt = 1 / 72
    pointer:update({
      origin = fixture.HEAD,
      direction = vector.normalize(point - fixture.HEAD),
      pose = lovr.math.newMat4():translate(fixture.HEAD),
      buttons = { left = held },
      grip = false,
      scrollX = 0,
      scrollY = (notches or 0) / dt,
      dt = dt,
    }, env.offered:all())
    env:run()
  end
  self.aim = function(env: Fixture, point: vector): ()
    local toward = vector.normalize(point - fixture.HAND)
    env.controls:pose(
      'right',
      lovr.math
        .newMat4()
        :translate(fixture.HAND)
        :rotate(-math.atan2(toward.x, -toward.z), 0, 1, 0)
        :rotate(math.asin(toward.y), 1, 0, 0)
    )
    env.controls:tracked('right', true)
    -- The ray's filter settles on where the hand points.
    env:run(20)
  end
  self.captured = function(env: Fixture): boolean
    for _, registration in assert(env.interaction.service):inspect().registrations do
      if registration.kind == 'session' then
        return true
      end
    end
    return false
  end
  self.close = function(env: Fixture): ()
    seat:destroy()
    env.session:close()
  end
  return self
end

return fixture
