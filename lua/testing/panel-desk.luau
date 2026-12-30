-- A desk of real window panels that the right controller points at and grabs through the shipped plugins, for tests that
-- follow hand motion from the headset to where a panel ends up. The workspace frame is the runtime's own space, and the
-- head is 1.5 metres up, facing -Z.
local native = require '@testing/native'
local session = require '@testing/session'
local vrUi = require '@testing/vr-ui'
local interaction = require '@lunette-contracts/interaction'
local laser = require '@lunette-contracts/laser'
local panels = require '@lunette-contracts/panels'
local facing = require '@lunette-plugins/manipulation/facing'

local panelDesk = {}

panelDesk.HEAD = vector.create(0, 1.5, 0)
-- Where the right hand is unless a test moves it.
panelDesk.HAND = vector.create(0.2, 1.2, -0.3)
-- Seconds in a frame of a 72 Hz headset.
panelDesk.FRAME = 1 / 72

local UP = vector.create(0, 1, 0)

export type Desk = {
  controls: vrUi.Fixture,
  session: session.Session,
  native: native.Fake,
  interactions: interaction.Service,
  interactionOwner: session.Context,
  lasers: laser.Service,
  hand: vector,
  -- Opens a window panel of a width and height in metres at a pose.
  window: (Desk, Mat4, number?, number?) -> panels.Panel,
  -- Turns the right controller to a yaw to the right and a pitch up, in radians.
  aim: (Desk, number, number) -> (),
  -- Points the right controller at a point.
  pointAt: (Desk, vector) -> (),
  -- Runs frames of a 72 Hz headset.
  run: (Desk, number?) -> (),
  -- Grips the panel that the controller points at, and checks that the grab holds it.
  grab: (Desk, panels.Panel) -> (),
  held: (Desk, panels.Panel) -> boolean,
  -- The direction of the right controller, and of the beam drawn from it.
  controller: (Desk) -> vector,
  beam: (Desk) -> vector,
  close: (Desk) -> (),
}

-- A pose at a point that faces the head upright, as the facing policy leaves a panel.
function panelDesk.facing(position: vector): Mat4
  local toward = assert(facing.toward(position, panelDesk.HEAD, UP, lovr.math.newMat4()), 'the point is not the head')
  return lovr.math.newMat4():translate(position):mul(toward)
end

-- The angle between two directions, in degrees.
function panelDesk.angle(first: vector, second: vector): number
  local chord = vector.magnitude(vector.normalize(first) - vector.normalize(second))
  return math.deg(2 * math.asin(math.min(chord / 2, 1)))
end

-- The angle between two poses' orientations, in degrees.
function panelDesk.turn(first: Mat4, second: Mat4): number
  local angle = facing.orientation(second):mul(facing.orientation(first):invert()):getOrientation()
  return math.deg(if angle > math.pi then 2 * math.pi - angle else angle)
end

-- Boots the panels, the pointers, and direct grab, with further entries after them.
function panelDesk.boot(entries: { session.Entry }?): Desk
  local all: { session.Entry } = {
    'frame',
    'theme',
    'surfaces',
    'panels',
    'drops',
    'focus',
    'bindings',
    'interaction',
    'laser',
    'desktop/render',
    'desktop/pointing',
    'desktop/grab',
  }
  for _, entry in entries or {} do
    all[#all + 1] = entry
  end
  local controls = vrUi.boot(all)
  controls:pose('head', lovr.math.newMat4():translate(panelDesk.HEAD))
  controls:tracked('head', true)
  controls:tracked('right', true)
  local running = assert(controls.session)
  local interactions = running:observe(interaction.capability)
  local lasers = running:observe(laser.capability)
  local registry = running:observe(panels.capability)
  local windows = 0
  local desk: Desk = {
    controls = controls,
    session = running,
    native = controls.native,
    interactions = assert(interactions.service),
    interactionOwner = assert(interactions.context),
    lasers = assert(lasers.service),
    hand = panelDesk.HAND,
  } :: any
  function desk:window(pose: Mat4, width: number?, height: number?): panels.Panel
    windows += 1
    local wide, high = width or 0.8, height or 0.5
    local window = self.native.newWindow(windows)
    window.width, window.height = wide * 1000, high * 1000
    return assert(registry.service):fromWindow(assert(registry.context), window, { pose = pose, width = wide })
  end
  function desk:aim(yaw: number, pitch: number)
    self.controls:pose('right', lovr.math.newMat4():translate(self.hand):rotate(-yaw, 0, 1, 0):rotate(pitch, 1, 0, 0))
  end
  function desk:pointAt(point: vector)
    local toward = vector.normalize(point - self.hand)
    self:aim(math.atan2(toward.x, -toward.z), math.asin(toward.y))
  end
  function desk:run(frames: number?)
    for _ = 1, frames or 1 do
      self.controls:step(panelDesk.FRAME)
      lovr.math.drain()
    end
  end
  function desk:held(panel: panels.Panel): boolean
    return self.interactions:sessionOf(assert(self.interactions:targetFor(panel))) ~= nil
  end
  function desk:grab(panel: panels.Panel)
    self:pointAt(facing.position(panel.pose))
    self:run(10)
    self.controls:button('right', 'grip', true)
    self:run()
    assert(self:held(panel), 'the grip grabs the panel')
  end
  function desk:controller(): vector
    return self.native.events.controllers.right.direction
  end
  function desk:beam(): vector
    table.clear(self.native.events.draw)
    self.controls:draw()
    for _, call in self.native.events.draw do
      if call[1] == 'line' then
        local from = vector.create(call[2] :: number, call[3] :: number, call[4] :: number)
        if vector.magnitude(from - self.hand) < 0.1 then
          local to = vector.create(call[5] :: number, call[6] :: number, call[7] :: number)
          return vector.normalize(to - from)
        end
      end
    end
    error 'panel desk: the right beam is not drawn'
  end
  function desk:close()
    self.controls:close()
  end
  return desk
end

return panelDesk
