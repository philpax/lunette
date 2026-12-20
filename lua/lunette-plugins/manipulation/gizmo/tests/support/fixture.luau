-- Starts the gizmo with the panels, selection, interaction, and history services under fake XR, with the head at the
-- origin of the default workspace frame, offers the panels for pointing as the desktop renderer does, and aims rays
-- from the head at the handles that the gizmo geometry places.
local testing = require '@testing'
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local panelsContract = require '@lunette-contracts/panels'
local interaction = require '@lunette-contracts/interaction'
local selectionContract = require '@lunette-contracts/selection'
local surfaces = require '@lunette-contracts/surfaces'
local history = require '@lunette-contracts/history'
local geometry = require '@lunette-plugins/manipulation/gizmo-geometry'
local gizmo = require '../../'

export type Options = {
  read config: gizmo.Config?,
  -- Entries started before the gizmo, such as `desktop/snapping`.
  read entries: { testing.Entry }?,
}

export type Fixture = {
  session: testing.Session,
  native: testing.Native,
  panels: panelsContract.Service,
  owner: testing.Context,
  service: interaction.Service,
  pointers: testing.Context,
  offered: surfaces.Service,
  selection: selectionContract.Service,
  history: history.Service,
  -- The settings that the gizmo saved, in order.
  saved: { { [string]: unknown } },
  -- A window of 800 by 600 logical pixels, 0.8 m wide, at the pose or one metre ahead of the head.
  window: (Fixture, number, Mat4?, number?, number?) -> (panelsContract.Panel, testing.Window),
  -- Selects the panel and lets a frame pass, so its gizmo shows.
  select: (Fixture, panelsContract.Panel) -> (),
  -- Where the gizmo stands on the panel as it is now, with the frame's axes when asked.
  placement: (Fixture, panelsContract.Panel, boolean?) -> geometry.Placement,
  -- Points the pointer from the head through the point, with the primary button held or not.
  point: (Fixture, interaction.Pointer, vector, boolean) -> (),
  -- Hovers the point, presses there, drags to the next point, releases there, and lets a frame pass.
  drag: (Fixture, interaction.Pointer, vector, vector) -> (),
  -- How many gizmos the surfaces service offers.
  gizmos: (Fixture) -> number,
  close: (Fixture) -> (),
}

local fixture = {}

-- The angle that an arrow subtends at the head, as the gizmo's default size.
fixture.ANGLE = math.rad(6)

-- The handle of a kind about an axis.
function fixture.handle(kind: geometry.Kind, axis: number): geometry.Handle
  for _, which in geometry.HANDLES do
    if which.kind == kind and which.axis == axis then
      return which
    end
  end
  error(`gizmo fixture: no {kind} handle about {axis}`)
end

-- The middle of a handle, where a ray at it lands.
function fixture.middle(placement: geometry.Placement, which: geometry.Handle): vector
  local shape = geometry.shape(placement, which)
  if shape.kind == 'arrow' then
    return (shape.neck + shape.tip) / 2
  elseif shape.kind == 'ring' then
    return shape.centre + (shape.u + shape.v) * (shape.radius / math.sqrt(2))
  end
  return shape.centre
end

-- A ray from the head through the point.
function fixture.input(point: vector, pressed: boolean): interaction.Input
  return {
    origin = vector.zero,
    direction = vector.normalize(point),
    pose = lovr.math.newMat4(),
    buttons = { left = pressed },
    grip = false,
    dt = 0.016,
  }
end

function fixture.new(options: Options?): Fixture
  local native = testing.native()
  native.events.headPose:set(lovr.math.newMat4())
  local seat = lunette.newSeat { name = 'gizmo' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  local saved: { { [string]: unknown } } = {}
  local entries: { testing.Entry } =
    { 'frame', 'theme', 'panels', 'surfaces', 'drops', 'focus', 'interaction', 'history', 'selection' }
  for _, entry in options and options.entries or {} do
    table.insert(entries, entry)
  end
  table.insert(entries, { id = 'desktop/gizmo', definition = gizmo.definition, config = options and options.config })
  local session = testing.boot(entries, {
    native = native,
    save = function(_id: string, changes: { [string]: unknown }): ()
      table.insert(saved, table.clone(changes))
    end,
  })
  local panels = session:observe(panelsContract.capability)
  local observed = session:observe(interaction.capability)
  session:use(plugin.consumer<<{}, {}>>({
    name = 'testing/gizmo-panels',
    requires = { surfaces.capability, panelsContract.capability },
    init = function(context: plugin.Context, _settings: {}): ()
      local service: surfaces.Service = context:require(surfaces.capability)
      local registry: panelsContract.Service = context:require(panelsContract.capability)
      service:offer(context, {
        name = 'gizmo-panels',
        list = function(): { interaction.Surface }
          return (registry:all() :: any) :: { interaction.Surface }
        end,
      })
    end,
  }).definition)
  local self = {} :: Fixture
  self.session = session
  self.native = native
  self.panels = assert(panels.service)
  self.owner = assert(panels.context)
  self.service = assert(observed.service)
  self.pointers = assert(observed.context)
  self.offered = assert(session:observe(surfaces.capability).service)
  self.selection = assert(session:observe(selectionContract.capability).service)
  self.history = assert(session:observe(history.capability).service)
  self.saved = saved
  self.window = function(
    env: Fixture,
    id: number,
    pose: Mat4?,
    curve: number?,
    axis: number?
  ): (panelsContract.Panel, testing.Window)
    local source = env.native.newWindow(id)
    source.width, source.height = 800, 600
    local panel = env.panels:fromWindow(env.owner, source, {
      pose = pose or lovr.math.newMat4():translate(0, 0, -1),
      width = 0.8,
      curve = curve,
      curveAxis = axis,
    })
    env.session:update(0.016)
    return panel, source
  end
  self.select = function(env: Fixture, panel: panelsContract.Panel): ()
    assert(env.selection:select(assert(env.service:targetFor(panel :: any))), 'the panel is selected')
    env.session:update(0.016)
  end
  self.placement = function(env: Fixture, panel: panelsContract.Panel, frameAxes: boolean?): geometry.Placement
    return geometry.place({
      pose = panel.pose,
      width = panel.width,
      height = panel.height,
      curve = panel.curve,
      curveAxis = panel.curveAxis,
    }, { head = vector.zero, angle = fixture.ANGLE, frameAxes = frameAxes == true })
  end
  self.point = function(env: Fixture, pointer: interaction.Pointer, point: vector, pressed: boolean): ()
    pointer:update(fixture.input(point, pressed), env.offered:all())
  end
  self.drag = function(env: Fixture, pointer: interaction.Pointer, from: vector, to: vector): ()
    env:point(pointer, from, false)
    env:point(pointer, from, true)
    assert(pointer.session, 'the press on the handle starts a session')
    env:point(pointer, to, true)
    env:point(pointer, to, false)
    -- The gizmo follows its panel at the next frame.
    env.session:update(0.016)
  end
  self.gizmos = function(env: Fixture): number
    local count = 0
    for _, surface in env.offered:all() do
      if surface.setPose == nil and surface.width == nil then
        count += 1
      end
    end
    return count
  end
  self.close = function(env: Fixture): ()
    seat:destroy()
    env.session:close()
  end
  return self
end

return fixture
