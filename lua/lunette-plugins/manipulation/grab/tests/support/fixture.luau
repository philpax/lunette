-- Starts the interaction service with direct grab, and makes pointers and posed surfaces that record their events.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local drops = require '@lunette-contracts/drops'
local store = require '@lunette-plugins/session/workspace-frame-store'

export type Fields = {
  read x: number?,
  read y: number?,
  read pose: Mat4?,
  read buttons: { [string]: boolean }?,
  read grip: boolean?,
  read scrollY: number?,
  read dt: number?,
}
export type Surface = {
  dead: boolean,
  grabbable: boolean?,
  transformLocked: boolean?,
  name: string,
  pose: Mat4,
  width: number,
  height: number,
  moves: number,
  raycast: (Surface, vector) -> (number?, number?, number?),
  project: (Surface, vector) -> (number, number, number),
  onPointer: (Surface, interaction.PointerEvent) -> (),
  setPose: (Surface, Mat4) -> (),
  setSize: (Surface, number) -> (),
  triggerGrabs: ((Surface, number, number) -> boolean)?,
  grabTarget: ((Surface) -> Surface?)?,
}
export type Event = { surface: Surface, event: interaction.PointerEvent }
export type Fixture = {
  session: testing.Session,
  native: testing.Native,
  service: interaction.Service,
  owner: testing.Context,
  events: { Event },
  drops: { drops.Drop },
  pointer: (Fixture, interaction.InteractorKind?) -> interaction.Pointer,
  surface: (Fixture, string, number?) -> Surface,
  update: (Fixture, interaction.Pointer, { Surface }, Fields?) -> (),
  matching: (Fixture, string, interaction.Pointer?, Surface?) -> { interaction.PointerEvent },
  -- Takes the messages of the errors reported since the last call.
  reports: (Fixture) -> { string },
  close: (Fixture) -> (),
}

-- `frame` is the workspace frame that surfaces are posed in, as the last persisted frame; the default frame is the
-- identity.
return function(frame: Mat4?): Fixture
  local native = testing.native()
  if frame then
    store.write(frame, store.EYE_HEIGHT)
  end
  local lunette = require '@lunette'
  local seat = lunette.newSeat { name = 'grab-fixture' }
  lunette.defaultSeat = function(): typeof(seat)
    return seat
  end
  local session = testing.start { 'drops', 'focus', 'interaction', 'desktop/grab' }
  local observed = session:observe(interaction.capability)
  local dropped = session:observe(drops.capability)
  local f: Fixture = {
    session = session,
    native = native,
    service = assert(observed.service),
    owner = assert(observed.context),
    events = {},
    drops = {},
  } :: any
  assert(dropped.service):onDropped(assert(dropped.context), {
    run = function(drop: drops.Drop)
      f.drops[#f.drops + 1] = drop
    end,
  })
  function f:pointer(kind: interaction.InteractorKind?): interaction.Pointer
    return self.service:newPointer(self.owner, { kind = kind })
  end
  -- A one-metre square facing the ray at depth `z`, hit where the ray's origin lies within it.
  function f:surface(name: string, z: number?): Surface
    local result: Surface = {
      dead = false,
      name = name,
      pose = lovr.math.newMat4():translate(0, 0, z or -2),
      width = 1,
      height = 1,
      moves = 0,
    } :: any
    function result:raycast(origin: vector): (number?, number?, number?)
      if math.abs(origin.x) <= 0.5 and math.abs(origin.y) <= 0.5 then
        return origin.x + 0.5, 0.5 - origin.y, 1
      end
      return nil, nil, nil
    end
    function result:project(origin: vector): (number, number, number)
      return origin.x + 0.5, 0.5 - origin.y, 1
    end
    function result:onPointer(event: interaction.PointerEvent)
      f.events[#f.events + 1] = { surface = self, event = event }
    end
    function result:setPose(pose: Mat4)
      self.moves += 1
      self.pose:set(pose)
    end
    function result:setSize(width: number)
      self.height = self.height * width / self.width
      self.width = width
    end
    return result
  end
  function f:update(pointer: interaction.Pointer, surfaces: { Surface }, fields: Fields?)
    local given: Fields = fields or {}
    local x, y = given.x or 0, given.y or 0
    pointer:update({
      origin = vector.pack(x, y, 0),
      direction = vector.pack(0, 0, -1),
      pose = given.pose or lovr.math.newMat4():translate(x, y, 0),
      buttons = given.buttons or {},
      grip = given.grip or false,
      scrollY = given.scrollY,
      dt = given.dt or 1,
    }, surfaces :: any)
  end
  function f:matching(kind: string, pointer: interaction.Pointer?, target: Surface?): { interaction.PointerEvent }
    local result: { interaction.PointerEvent } = {}
    for _, entry in self.events do
      local event = entry.event
      if
        event.kind == kind
        and (not pointer or event.pointer == pointer)
        and (not target or entry.surface == target)
      then
        result[#result + 1] = event
      end
    end
    return result
  end
  function f:reports(): { string }
    local messages: { string } = {}
    for _, report in self.native.events.reported do
      messages[#messages + 1] = report.message
    end
    table.clear(self.native.events.reported)
    return messages
  end
  function f:close()
    self.session:close()
  end
  return f
end
