-- Starts the interaction provider and the frame provider that drives its clock and key routing, with two owners in
-- composition order, records drops, and makes posed surfaces.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local drops = require '@lunette-contracts/drops'

export type Surface = {
  dead: boolean,
  hidden: boolean?,
  transformLocked: boolean?,
  pose: Mat4,
  width: number,
  height: number,
  raycast: (Surface, vector) -> (number?, number?, number?),
  onPointer: (Surface, interaction.PointerEvent) -> (),
  setPose: (Surface, Mat4) -> (),
  setSize: (Surface, number) -> (),
}
export type Fixture = {
  session: testing.Session,
  native: testing.Native,
  service: interaction.Service,
  -- The earlier owner in composition order.
  owner: testing.Context,
  -- The later owner in composition order.
  other: testing.Context,
  observed: testing.Observed<interaction.Service>,
  later: testing.Observed<interaction.Service>,
  drops: { drops.Drop },
  -- The kinds of the pointer events that surfaces received, in order.
  events: { string },
  surface: (Fixture, number?) -> Surface,
  target: (Fixture, Surface) -> interaction.Target,
  pointer: (Fixture, interaction.InteractorKind?) -> interaction.Pointer,
  -- Takes the messages of the errors reported since the last call.
  reports: (Fixture) -> { string },
  close: (Fixture) -> (),
}

-- `entries` are started besides the interaction service, such as `bindings`.
return function(entries: { string }?): Fixture
  local native = testing.native()
  local lunette = require '@lunette'
  local seat = lunette.newSeat { name = 'sessions-fixture' }
  lunette.defaultSeat = function(): typeof(seat)
    return seat
  end
  local started = { 'frame', 'drops', 'focus', 'interaction' }
  for _, entry in entries or {} do
    table.insert(started, entry)
  end
  local session = testing.boot(started, { native = native })
  local observed = session:observe(interaction.capability)
  local later = session:observe(interaction.capability)
  local dropped = session:observe(drops.capability)
  local f: Fixture = {
    session = session,
    native = native,
    service = assert(observed.service),
    owner = assert(observed.context),
    other = assert(later.context),
    observed = observed,
    later = later,
    drops = {},
    events = {},
  } :: any
  assert(dropped.service):onDropped(assert(dropped.context), {
    run = function(drop: drops.Drop)
      f.drops[#f.drops + 1] = drop
    end,
  })
  function f:surface(z: number?): Surface
    local result: Surface = {
      dead = false,
      pose = lovr.math.newMat4():translate(0, 0, z or -2),
      width = 1,
      height = 0.5,
    } :: any
    function result:raycast(origin: vector): (number?, number?, number?)
      return origin.x + 0.5, 0.5 - origin.y, 1
    end
    function result:onPointer(event: interaction.PointerEvent)
      f.events[#f.events + 1] = event.kind
    end
    function result:setPose(pose: Mat4)
      self.pose:set(pose)
    end
    function result:setSize(width: number)
      self.height = self.height * width / self.width
      self.width = width
    end
    return result
  end
  function f:target(surface: Surface): interaction.Target
    return assert(self.service:targetFor(surface :: any), 'a posed surface has a target')
  end
  function f:pointer(kind: interaction.InteractorKind?): interaction.Pointer
    return self.service:newPointer(self.owner, { kind = kind })
  end
  function f:reports(): { string }
    local messages: { string } = {}
    for _, report in self.native.events.reported do
      messages[#messages + 1] = report.message
    end
    table.clear(self.native.events.reported)
    return messages
  end
  -- The fixture's default seat goes first, because closing the session checks that every native resource is gone.
  function f:close()
    if not seat.dead then
      seat:destroy()
    end
    self.session:close()
  end
  return f
end
