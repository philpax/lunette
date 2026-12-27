-- Drives the simulated head from the desktop window while the headset has no session, in place of LÖVR's simulator.
-- Dragging with the look button over empty space pulls the scene around the head, and the movement keys move it while
-- nothing has keyboard focus or while the button is held, so the primary button stays free for the mouse pointer and
-- typing into a focused window does not move the head. See README.md.
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local focus = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local surfaces = require '@lunette-contracts/surfaces'
local picking = require '@lunette-plugins/interaction/picking'
local registrations = require '@lunette-plugins/input/binding-registrations'
local config = require '@self/config'
local head = require '@self/private/head'

export type Config = config.Config
export type Settings = config.Settings

local BUTTONS: { [string]: number } = { secondary = 2, middle = 3 }

-- The movement keys apply with no modifier held other than the speed modifiers, so each takes every combination of
-- those.
local SPEED_MODIFIERS: { { bindings.Modifier } } = { {}, { 'shift' }, { 'control' }, { 'shift', 'control' } }
local MOVE_LABEL = 'with no modifier held other than Shift or Ctrl'

local function held(keys: { KeyCode }): { bindings.Input }
  local inputs: { bindings.Input } = {}
  for _, modifiers in SPEED_MODIFIERS do
    local input: bindings.KeyInput = { kind = 'key', controls = keys, modifiers = modifiers, gestures = { 'hold' } }
    table.insert(inputs, input)
  end
  return inputs
end

local function bindingSpecs(settings: Settings): { bindings.Spec }
  local button: bindings.MouseControl = if settings.lookButton == 'middle' then 'middle' else 'secondary'
  return {
    {
      name = 'look',
      title = 'Look around',
      description = 'Turns the head by dragging the scene.',
      context = 'always',
      availability = 'simulator',
      keyboardMouse = {
        label = `{if button == 'middle' then 'Middle' else 'Secondary'} drag in the desktop window while the cursor points at no surface`,
        inputs = { { kind = 'mouse', controls = { button }, gestures = { 'drag' }, surfaces = { 'empty' } } },
      },
    },
    {
      name = 'move',
      title = 'Move',
      description = 'Moves the head forward, back, left, or right along its view.',
      context = 'always',
      availability = 'simulator',
      keyboardMouse = {
        label = 'W, A, S, and D, or the arrow keys, ' .. MOVE_LABEL,
        inputs = held { 'w', 'a', 's', 'd', 'up', 'down', 'left', 'right' },
      },
    },
    {
      name = 'rise',
      title = 'Move up',
      description = 'Moves the head up.',
      context = 'always',
      availability = 'simulator',
      keyboardMouse = { label = 'Q, ' .. MOVE_LABEL, inputs = held { 'q' } },
    },
    {
      name = 'descend',
      title = 'Move down',
      description = 'Moves the head down.',
      context = 'always',
      availability = 'simulator',
      keyboardMouse = { label = 'E, ' .. MOVE_LABEL, inputs = held { 'e' } },
    },
    {
      name = 'faster',
      title = 'Move faster',
      description = 'Moves the head faster while held.',
      context = 'always',
      availability = 'simulator',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'lshift', 'rshift' }, gestures = { 'hold' } } } },
    },
    {
      name = 'slower',
      title = 'Move slower',
      description = 'Moves the head slower while held.',
      context = 'always',
      availability = 'simulator',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'lctrl', 'rctrl' }, gestures = { 'hold' } } } },
    },
  }
end

-- The view the simulator window shows, or nil while a headset session runs.
local function simulatorView(): head.View?
  local headset = lovr.headset
  if not headset or headset.isActive() then
    return nil
  end
  local left, right, up, down = headset.getViewAngles(1)
  if not left or not right or not up or not down then
    return nil
  end
  return { left = left, right = right, up = up, down = down }
end

-- The movement and speed keys held now, each while its binding applies. Another modifier held, such as Alt or Super,
-- stops movement, so a chord with it never moves the head. The frame's key state answers for the desktop window and
-- host input capture alike, so captured keys move the head too.
local function keys(bound: registrations.Set, frameService: frame.Service): head.Keys
  local function down(...: KeyCode): boolean
    for index = 1, select('#', ...) do
      if frameService:isKeyDown((select(index, ...))) then
        return true
      end
    end
    return false
  end
  local free = not down('lalt', 'ralt', 'lgui', 'rgui')
  local moving = free and bound:applies('move', 'keyboardMouse')
  local rising = free and bound:applies('rise', 'keyboardMouse')
  local descending = free and bound:applies('descend', 'keyboardMouse')
  return {
    forward = moving and down('w', 'up'),
    backward = moving and down('s', 'down'),
    left = moving and down('a', 'left'),
    right = moving and down('d', 'right'),
    up = rising and down 'q',
    down = descending and down 'e',
    sprint = bound:applies('faster', 'keyboardMouse') and down('lshift', 'rshift'),
    walk = bound:applies('slower', 'keyboardMouse') and down('lctrl', 'rctrl'),
  }
end

-- Whether the window's cursor points at no surface, which is where a look drag starts.
local function overEmptySpace(surfaceService: surfaces.Service, x: number, y: number, view: head.View): boolean
  local width, height = lovr.system.getWindowDimensions()
  local headset = lovr.headset
  if not headset or width <= 0 or height <= 0 then
    return true
  end
  local px, py, pz, angle, ax, ay, az = headset.getPose 'head'
  local pose = lovr.math.newMat4(px, py, pz, angle, ax, ay, az)
  local dx, dy, dz = vector.unpack(head.windowDirection(x, y, width, height, view))
  local rx, ry, rz = pose:mul(dx, dy, dz, 0)
  local hit = picking.pick(surfaceService:all(), vector.pack(px, py, pz), vector.pack(rx, ry, rz), math.huge)
  return hit == nil
end

local function init(context: plugin.Context, settings: Settings): ()
  local frameService: frame.Service = context:require(frame.capability)
  local focusService: focus.Service = context:require(focus.capability)
  local surfaceService: surfaces.Service = context:require(surfaces.capability)
  local bound = registrations.connect(context, 'desktop/simulator/bindings', bindingSpecs(settings))
  local button = BUTTONS[settings.lookButton]
  -- The target the drags set, and the view shown on its way there.
  local target: head.State? = nil
  local shownYaw, shownPitch = 0, 0
  local looking = false

  frameService:onMouse(context, {
    run = function(event: frame.HostMouseEvent): ()
      -- The look drag follows the desktop window's cursor, which captured motion does not move.
      if event.source ~= 'window' then
        return
      end
      if event.kind == 'press' and event.button == button then
        local view = simulatorView()
        looking = view ~= nil
          and bound:applies('look', 'keyboardMouse')
          and overEmptySpace(surfaceService, event.x, event.y, view)
      elseif event.kind == 'release' and event.button == button then
        looking = false
      elseif event.kind == 'move' and looking and target then
        local view = simulatorView()
        local width, height = lovr.system.getWindowDimensions()
        if view and width > 0 and height > 0 then
          local yaw, pitch =
            head.drag(event.x - event.dx, event.y - event.dy, event.x, event.y, width, height, view, settings.lookScale)
          target = head.turn(target, yaw, pitch)
        end
      end
    end,
  })

  frameService:onSimulate(context, {
    run = function(dt: number): ()
      local headset = assert(lovr.headset, 'the simulator runs with the headset module')
      local current: head.State
      if target then
        current = target
      else
        current = head.fromPose(vector.pack(headset.getPosition 'head'), vector.pack(headset.getDirection 'head'))
        shownYaw, shownPitch = current.yaw, current.pitch
      end
      if looking or focusService:focused() == nil then
        current = head.move(current, keys(bound, frameService), settings, dt)
      end
      target = current
      shownYaw = head.follow(shownYaw, current.yaw, settings.smoothing, dt)
      shownPitch = head.follow(shownPitch, current.pitch, settings.smoothing, dt)
      local x, y, z = vector.unpack(current.position)
      local angle, ax, ay, az = head.angleAxis { position = current.position, yaw = shownYaw, pitch = shownPitch }
      headset.setPose('head', x, y, z, angle, ax, ay, az)
    end,
  })
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/simulator',
  requires = { frame.capability, focus.capability, surfaces.capability },
  schema = config.schema,
  init = init,
}
