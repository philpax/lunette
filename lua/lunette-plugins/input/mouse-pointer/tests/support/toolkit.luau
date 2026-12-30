-- Boots a toolkit panel with a button and a scroll recorder ahead of the fake head, with the mouse pointer, and moves
-- the cursor onto its nodes.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local fixture = require '@testing/ui-host'
local mousePointer = require '@lunette-plugins/input/mouse-pointer'
local element = uiHost.element

local toolkit = {}

-- Radians that the cursor turns per count, however fast the motion.
local TURN = 0.002

export type Scene = {
  state: fixture.State,
  log: { string },
  activations: number,
  scrolls: { { number } },
}

-- A panel with one button, ahead of the fake head, and the mouse pointer, which drives a headset session only when its
-- configuration asks.
function toolkit.boot(config: { [string]: any }?): Scene
  local scene: Scene = { log = {}, activations = 0, scrolls = {} } :: any
  local settings = table.clone(config or { headset = true })
  settings.speed = { slow = TURN, fast = TURN }
  scene.state = fixture.boot {
    setup = function(service: uiHost.Service, owner: any)
      fixture.registerKinds(service, owner, scene.log)
      service:registerKind(owner, {
        name = 'test/scroll-recorder',
        layout = {
          kind = 'container',
          style = function(): any
            return { width = 0.04, height = 0.02 }
          end,
        },
        event = function(_node: uiHost.Node, event: uiHost.Event, base: (uiHost.Node, uiHost.Event) -> ())
          if event.kind == 'scroll' then
            local scroll = event :: any
            table.insert(scene.scrolls, { scroll.dx, scroll.dy })
          else
            base(_node, event)
          end
        end,
      })
    end,
    plugins = { { definition = mousePointer.definition, config = settings } },
  }
  fixture.show(
    scene.state,
    element('test/column', {
      padding = 0.01,
      gap = 0.01,
      element('test/button', {
        key = 'go',
        onActivate = function()
          scene.activations += 1
        end,
        element('test/leaf', { width = 0.04, height = 0.02 }),
      }),
      element('test/scroll-recorder', { key = 'wheel' }),
    })
  )
  return scene
end

-- The cursor's point, from where it draws.
function toolkit.cursorPoint(scene: Scene): vector?
  local found: vector? = nil
  for _, call in ipairs(scene.state.fixture.native.events.draw) do
    if call[1] == 'sphere' then
      found = vector.pack(call[2] :: number, call[3] :: number, call[4] :: number)
    end
  end
  return found
end

function toolkit.frame(scene: Scene): ()
  table.clear(scene.state.fixture.native.events.draw)
  scene.state.fixture:step()
  scene.state.fixture:draw()
end

-- Moves the cursor onto a node: a first movement makes the pointer, which lands ahead of the head on the panel, and
-- then further movements turn it to the node.
function toolkit.moveTo(scene: Scene, path: string, move: ((number, number) -> ())?): ()
  local motion = move or function(dx: number, dy: number)
    lovr.mousemoved(400, 300, dx, dy)
  end
  motion(0, 0)
  toolkit.frame(scene)
  local node = assert(scene.state.panel:find(path), `no node at {path}`)
  local hx, hy, hz = scene.state.fixture.native.events.headPose:getPosition()
  local nx, ny, nz = node:pose():getPosition()
  local wanted = vector.normalize(vector.pack(nx - hx, ny - hy, nz - hz))
  for _ = 1, 4 do
    local here = assert(toolkit.cursorPoint(scene), 'the cursor draws')
    local toward = vector.normalize(here - vector.pack(hx, hy, hz))
    local yaw = math.atan2(wanted.x, -wanted.z) - math.atan2(toward.x, -toward.z)
    local pitch = math.asin(wanted.y) - math.asin(toward.y)
    motion(yaw / TURN, -pitch / TURN)
    toolkit.frame(scene)
  end
end

function toolkit.spheres(scene: Scene): { testing.DrawCall }
  local found: { testing.DrawCall } = {}
  for _, call in ipairs(scene.state.fixture.native.events.draw) do
    if call[1] == 'sphere' then
      found[#found + 1] = call
    end
  end
  return found
end

function toolkit.mouseSeats(scene: Scene): number
  local count = 0
  for _, seat in scene.state.fixture.native.events.seats do
    if seat.name == 'mouse' and not seat.dead then
      count += 1
    end
  end
  return count
end

return toolkit
