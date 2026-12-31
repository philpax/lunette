-- Starts the interaction service with snapping under the frame provider and fake XR, offers posed panels through the
-- surfaces service, begins sessions on them, and reads the guides that a frame draws.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local surfaces = require '@lunette-contracts/surfaces'
local curved = require '@lunette-plugins/graphics/curved-surface'
local snapping = require '../../'

export type Panel = {
  dead: boolean,
  name: string,
  pose: Mat4,
  width: number,
  height: number,
  curve: number?,
  curveAxis: number?,
  raycast: (Panel, vector) -> (number?, number?, number?),
  onPointer: (Panel, interaction.PointerEvent) -> (),
  setPose: (Panel, Mat4) -> (),
  setSize: (Panel, number) -> (),
  -- A resizable panel's content size, at a thousand units a metre.
  contentWidth: number?,
  contentHeight: number?,
  setContentSize: ((Panel, number, number, number?, interaction.Anchor?) -> ())?,
}
export type Options = {
  read config: snapping.Config?,
  -- Entries started besides the interaction service and snapping, such as `laser` or `bindings`.
  read entries: { string }?,
}
-- A guide as drawn, with its ends in runtime space.
export type Drawn = { from: vector, to: vector, radius: number }
export type Fixture = {
  session: testing.Session,
  native: testing.Native,
  service: interaction.Service,
  owner: testing.Context,
  panels: { Panel },
  -- How many times the surfaces service has listed the panels.
  listed: number,
  -- A metre-wide, half-metre-high flat panel facing +Z at a position, turned by a yaw.
  panel: (Fixture, string, number, number, number, number?) -> Panel,
  -- A panel as `panel` makes, whose content resizes at a thousand units a metre.
  resizable: (Fixture, string, number, number, number) -> Panel,
  pointer: (Fixture, interaction.InteractorKind) -> interaction.Pointer,
  begin: (Fixture, Panel, interaction.Pointer?, { interaction.Constraint }?) -> interaction.SessionControl,
  -- Begins a resize drag of the given edges.
  resize: (Fixture, Panel, interaction.Pointer, interaction.ResizeEdges) -> interaction.SessionControl,
  -- Holds the named keys, and releases every other.
  keys: (Fixture, { string }) -> (),
  -- Presses or releases the upper face button of the left controller.
  upper: (Fixture, boolean) -> (),
  -- Draws a frame and answers the guides drawn.
  guides: (Fixture) -> { Drawn },
  close: (Fixture) -> (),
}

return function(options: Options?): Fixture
  local native = testing.native()
  native.events.headPose:set(lovr.math.newMat4())
  native.events.controllers.left = {
    tracked = true,
    origin = vector.zero,
    direction = vector.pack(0, 0, -1),
    pose = lovr.math.newMat4(),
    buttons = {},
    axisX = 0,
    axisY = 0,
  }
  local entries: { testing.Entry } = { 'frame', 'theme', 'surfaces', 'drops', 'focus', 'interaction' }
  for _, entry in options and options.entries or {} do
    table.insert(entries, entry)
  end
  table.insert(entries, {
    id = 'desktop/snapping',
    definition = snapping.definition,
    config = options and options.config or {},
  })
  local session = testing.boot(entries, { native = native })
  local observed = session:observe(interaction.capability)
  local offers = session:observe(surfaces.capability)
  local f: Fixture = {
    session = session,
    native = native,
    service = assert(observed.service),
    owner = assert(observed.context),
    panels = {},
    listed = 0,
  } :: any
  assert(offers.service):offer(assert(offers.context), {
    name = 'snapping-fixture',
    list = function(): { interaction.Surface }
      f.listed += 1
      return f.panels :: any
    end,
  })
  function f:panel(name: string, x: number, y: number, z: number, yaw: number?): Panel
    local result: Panel = {
      dead = false,
      name = name,
      pose = lovr.math.newMat4():translate(x, y, z):rotate(yaw or 0, 0, 1, 0),
      width = 1,
      height = 0.5,
    } :: any
    function result:raycast(_origin: vector): (number?, number?, number?)
      return nil, nil, nil
    end
    function result:onPointer(_event: interaction.PointerEvent) end
    function result:setPose(pose: Mat4)
      self.pose:set(pose)
    end
    function result:setSize(width: number)
      self.height = self.height * width / self.width
      self.width = width
    end
    table.insert(self.panels, result)
    return result
  end
  function f:resizable(name: string, x: number, y: number, z: number): Panel
    local result = self:panel(name, x, y, z)
    result.contentWidth, result.contentHeight = 1000, 500
    function result:setContentSize(width: number, height: number, _metres: number?, anchor: interaction.Anchor?)
      self.contentWidth, self.contentHeight = width, height
      self.width, self.height = width / 1000, height / 1000
      if anchor then
        self.pose:set(curved.anchored(anchor, self.width, self.height, self.curve or 0))
      end
    end
    return result
  end
  function f:pointer(kind: interaction.InteractorKind): interaction.Pointer
    return self.service:newPointer(self.owner, { kind = kind })
  end
  function f:begin(
    panel: Panel,
    pointer: interaction.Pointer?,
    constraints: { interaction.Constraint }?
  ): interaction.SessionControl
    local target = assert(self.service:targetFor(panel :: any), 'the panel is a target')
    return assert(self.service:begin(self.owner, { target = target, interactor = pointer, constraints = constraints }))
  end
  function f:resize(
    panel: Panel,
    pointer: interaction.Pointer,
    edges: interaction.ResizeEdges
  ): interaction.SessionControl
    local target = assert(self.service:targetFor(panel :: any), 'the panel is a target')
    return assert(self.service:begin(self.owner, { target = target, interactor = pointer, edges = edges }))
  end
  function f:keys(names: { string })
    table.clear(self.native.events.held)
    for _, name in names do
      self.native.events.held[name] = true
    end
  end
  function f:upper(down: boolean)
    self.native.events.controllers.left.buttons.y = down
  end
  function f:guides(): { Drawn }
    table.clear(self.native.events.draw)
    self.session:draw()
    local drawn: { Drawn } = {}
    for _, call in self.native.events.draw do
      if call[1] == 'capsule' then
        local transform = call.transform
        drawn[#drawn + 1] = {
          from = transform:mul(call[2] :: vector),
          to = transform:mul(call[3] :: vector),
          radius = call[4] :: number,
        }
      end
    end
    return drawn
  end
  function f:close()
    self.session:close()
  end
  return f
end
