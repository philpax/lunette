-- Starts the interaction service with direct grab under the frame provider and fake XR, and makes pointers, posed
-- surfaces that record their events, and head poses.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local drops = require '@lunette-contracts/drops'
local store = require '@lunette-plugins/session/workspace-frame-store'

export type Fields = {
  read x: number?,
  read y: number?,
  read pose: Mat4?,
  read directPose: Mat4?,
  read buttons: { [string]: boolean }?,
  read grip: boolean?,
  read scrollX: number?,
  read scrollY: number?,
  read dt: number?,
}
export type Surface = {
  dead: boolean,
  hidden: boolean?,
  grabbable: boolean?,
  selectable: boolean?,
  placementKey: string?,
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
export type Options = {
  -- The workspace frame that surfaces are posed in, as the last persisted frame. The default frame is the identity.
  read frame: Mat4?,
  -- Entries started besides the interaction service and direct grab, such as `menu` or `bindings`.
  read entries: { string }?,
}
export type Fixture = {
  session: testing.Session,
  native: testing.Native,
  service: interaction.Service,
  owner: testing.Context,
  events: { Event },
  drops: { drops.Drop },
  pointer: (Fixture, interaction.InteractorKind?, interaction.TuningOverride?) -> interaction.Pointer,
  surface: (Fixture, string, number?) -> Surface,
  update: (Fixture, interaction.Pointer, { Surface }, Fields?) -> (),
  -- Places the head in runtime space.
  head: (Fixture, Mat4) -> (),
  -- Holds the named keys, and releases every other.
  keys: (Fixture, { string }) -> (),
  -- Advances the frame clock, which ends coalescing sessions and lost interactors.
  tick: (Fixture, number) -> (),
  matching: (Fixture, string, interaction.Pointer?, Surface?) -> { interaction.PointerEvent },
  -- Takes the messages of the errors reported since the last call.
  reports: (Fixture) -> { string },
  close: (Fixture) -> (),
}

return function(options: Options?): Fixture
  local native = testing.native()
  local frame = options and options.frame
  if frame then
    store.write(frame, store.EYE_HEIGHT)
  end
  local lunette = require '@lunette'
  local seat = lunette.newSeat { name = 'grab-fixture' }
  lunette.defaultSeat = function(): typeof(seat)
    return seat
  end
  native.events.headPose:set(lovr.math.newMat4())
  local entries = { 'frame', 'drops', 'focus', 'interaction', 'desktop/grab' }
  for _, entry in options and options.entries or {} do
    table.insert(entries, entry)
  end
  local session = testing.boot(entries, { native = native })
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
  function f:pointer(kind: interaction.InteractorKind?, tuning: interaction.TuningOverride?): interaction.Pointer
    return self.service:newPointer(self.owner, { kind = kind, tuning = tuning })
  end
  -- A one-metre square facing +Z at depth `z`, hit where the ray's origin lies within it.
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
      directPose = given.directPose,
      buttons = given.buttons or {},
      grip = given.grip or false,
      scrollX = given.scrollX,
      scrollY = given.scrollY,
      dt = given.dt or 1,
    }, surfaces :: any)
  end
  function f:head(pose: Mat4)
    self.native.events.headPose:set(pose)
  end
  function f:keys(names: { string })
    table.clear(self.native.events.held)
    for _, name in names do
      self.native.events.held[name] = true
    end
  end
  function f:tick(dt: number)
    self.session:update(dt)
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
  -- The fixture's default seat goes first, because closing the session checks that every native resource is gone.
  function f:close()
    if not seat.dead then
      seat:destroy()
    end
    self.session:close()
  end
  return f
end
