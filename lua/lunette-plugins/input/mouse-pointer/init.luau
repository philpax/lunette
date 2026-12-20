-- Drives one interaction pointer from the mouse while LÖVR's desktop window receives mouse input. The ray starts at
-- the head and points through a cursor that mouse movement turns, or, in the desktop simulator, through the window's
-- own cursor. The pointer and its seat are made at the first
-- movement, so a session without a mouse has no extra seat and draws no cursor.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'
local surfaces = require '@lunette-contracts/surfaces'
local theme = require '@lunette-contracts/theme'
local passState = require '@lunette-plugins/graphics/pass-state'
local registrations = require '@lunette-plugins/input/binding-registrations'
local config = require '@self/config'
local cursor = require '@self/private/cursor'
local buttons = require '@self/private/buttons'

export type Config = config.Config
export type Settings = config.Settings

type Mouse = {
  read pointer: interaction.Pointer,
  read seat: lunette.Seat,
}

-- The ray of the latest pointing update, which the cursor is drawn along.
type Ray = {
  read origin: vector,
  read direction: vector,
}

local required: plugin.Declaration = {
  frame.capability,
  interaction.capability,
  surfaces.capability,
  theme.capability,
}

-- The view the desktop simulator shows in its window, or nil while a headset session runs. LÖVR answers the
-- simulator's view angles from the window.
local function simulatorView(): cursor.View?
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

local function headPose(): Mat4?
  local headset = lovr.headset
  if not headset or not headset.isTracked 'head' then
    return nil
  end
  local x, y, z, angle, ax, ay, az = headset.getPose 'head'
  return lovr.math.newMat4():translate(x, y, z):rotate(angle, ax, ay, az)
end

-- The pointer's own seat gives native windows a separate pointer and keyboard focus from the controllers. The wheel
-- reaches the pointer as a rate over the frame, so the scroll scale converts a wheel unit to pixels and the push scale
-- converts it to metres, with no dead zone.
local function makeMouse(context: plugin.Context, settings: Settings): Mouse
  local interactionService: interaction.Service = context:require(interaction.capability)
  local made = context:resource(context, function(): (Mouse, () -> ())
    local seat = lunette.newSeat { name = 'mouse' }
    local ok, pointer = pcall(function(): interaction.Pointer
      return interactionService:newPointer(context, {
        kind = 'mouse',
        seat = seat,
        tuning = { scrollScale = settings.scrollScale, scrollDeadZone = 0, reachScale = settings.pushScale },
      })
    end)
    if not ok then
      seat:destroy()
      error(pointer, 0)
    end
    local created: Mouse = { pointer = pointer, seat = seat }
    return created,
      function()
        local released, failure = pcall(function()
          pointer:destroy()
        end)
        if not seat.dead then
          seat:destroy()
        end
        if not released then
          error(failure, 0)
        end
      end
  end)
  return made
end

local function drawCursor(pass: Pass, position: vector, radius: number, color: theme.Color): ()
  local x, y, z = vector.unpack(position)
  passState.withRestore(pass, function()
    pass:setShader()
    pass:setMaterial(nil)
    pass:setColor(color[1], color[2], color[3], color[4])
    pass:setDepthTest()
    pass:setDepthWrite(false)
    pass:sphere(x, y, z, radius)
  end)
end

local function init(context: plugin.Context, settings: Settings): ()
  -- Registered at activation, before any mouse input, so the bindings exist without a mouse. The interaction service
  -- delivers presses and the wheel to the content under the cursor.
  local bound = registrations.connect(context, 'desktop/mouse-pointer/bindings', {
    {
      name = 'press',
      description = 'Presses the left, right, or middle button on the content under the cursor.',
      context = 'always',
      keyboardMouse = {
        label = 'Primary, secondary, or middle button on content',
        inputs = {
          {
            kind = 'mouse',
            controls = { 'primary', 'secondary', 'middle' },
            gestures = { 'tap', 'drag' },
            surfaces = { 'content' },
          },
        },
      },
    },
    {
      name = 'scroll',
      description = 'Scrolls the content under the cursor.',
      context = 'always',
      keyboardMouse = {
        label = 'Wheel on content',
        inputs = { { kind = 'mouse', controls = { 'wheel' }, surfaces = { 'content' } } },
      },
    },
    {
      name = 'clear-focus',
      description = 'Ends the keyboard focus that a mouse click gave a window.',
      context = 'always',
      keyboardMouse = {
        label = 'Primary click on empty space',
        inputs = { { kind = 'mouse', controls = { 'primary' }, surfaces = { 'empty' } } },
      },
    },
    -- A session that the mouse drives holds key routing, so the modifier reaches the session rather than the broker,
    -- and the plugin reads it from the frame's key state.
    {
      name = 'precision',
      description = "Reduces the cursor's gain during any manipulation that the mouse drives, while held.",
      context = 'session',
      keyboardMouse = {
        label = 'Hold Shift',
        inputs = { { kind = 'key', controls = { 'lshift', 'rshift' }, gestures = { 'hold' } } },
      },
    },
  })
  local frameService: frame.Service = context:require(frame.capability)
  local surfaceService: surfaces.Service = context:require(surfaces.capability)
  local themes = context:require(theme.capability)

  local aim = cursor.CENTRE
  -- The aim through the window's cursor at the last movement in the simulator, which the precision modifier measures
  -- the window cursor's movement from.
  local windowAim: cursor.Aim? = nil
  local held = buttons.new()
  local wheelX, wheelY = 0, 0
  local mouse: Mouse? = nil
  local ray: Ray? = nil
  local withdrawn = false
  -- Seconds since the last mouse input. In a headset session the cursor sits ahead of the head, so after a while
  -- without input it withdraws rather than hovering whatever the user looks at.
  local idle = 0

  -- Whether the mouse drives a manipulation now.
  local function driving(): boolean
    local current = mouse
    return current ~= nil and not current.pointer.dead and current.pointer.session ~= nil
  end

  -- The fraction of the cursor's gain that applies now: the precision fraction while the modifier is held during a
  -- manipulation that the mouse drives, and full gain otherwise.
  local function gain(): number
    if not driving() or not bound:applies('precision', 'keyboardMouse') then
      return 1
    end
    local shift = frameService:isKeyDown 'lshift' or frameService:isKeyDown 'rshift'
    return if shift then settings.precision else 1
  end

  frameService:onMouse(context, {
    run = function(event: frame.HostMouseEvent)
      local view = simulatorView()
      if not view and not settings.headset then
        return
      end
      idle = 0
      if event.kind == 'move' then
        local fraction = gain()
        -- In the simulator the ray follows the window's own cursor, except while the window holds the mouse in
        -- relative mode to turn the head, where the cursor has no place and the aim stays put. During a manipulation
        -- that the mouse drives, the ray instead turns by the window cursor's turn at the cursor's gain, so the
        -- precision modifier slows it and its release leaves the ray where it is. The ray returns to the window's
        -- cursor at the first movement after the manipulation ends.
        if not view then
          aim = cursor.move(aim, event.dx * fraction, event.dy * fraction, settings)
        elseif lovr.system.getMouseMode() ~= 'relative' then
          local width, height = lovr.system.getWindowDimensions()
          if width > 0 and height > 0 then
            local through = cursor.fromWindow(event.x, event.y, width, height, view)
            local last = windowAim
            aim = if last and driving() then cursor.toward(aim, last, through, fraction) else through
            windowAim = through
          end
        end
        if not mouse then
          mouse = makeMouse(context, settings)
        end
      elseif event.kind == 'press' then
        local button = buttons.fromNumber(event.button)
        if button then
          buttons.press(held, button, event.source)
        end
        -- A primary click on empty space ends the keyboard focus the mouse gave, as on a desktop, so keys stop going
        -- to the window that was clicked last.
        local current = mouse
        if
          button == 'left'
          and current
          and not current.pointer.dead
          and current.pointer.hovered == nil
          and bound:applies('clear-focus', 'keyboardMouse')
        then
          current.pointer:focus(nil)
        end
      elseif event.kind == 'release' then
        local button = buttons.fromNumber(event.button)
        if button then
          buttons.release(held, button)
        end
      elseif mouse then
        wheelX += event.dx
        wheelY += event.dy
      end
    end,
  })

  -- The releases of the buttons that capture holds when it ends go to the host desktop, so their presses cancel as on
  -- tracking loss: content receives a cancel, which activates nothing, and a native window receives the release,
  -- because a Wayland pointer has no cancellation.
  context:on {
    event = lunette.onInputCaptureChanged,
    run = function(event: lunette.InputCaptureChangedEvent): ()
      if event.change ~= 'ended' or not buttons.forget(held, 'capture') then
        return
      end
      local current = mouse
      if current and not current.pointer.dead then
        current.pointer:withdraw()
      end
    end,
  }

  -- Picking follows this frame's scene geometry, as the controller rays do. The ray passes through no gain pipeline
  -- and no trigger lock, because a mouse does not move when its button is pressed.
  frameService:onUpdate(context, {
    phase = 'pointing',
    run = function(dt: number)
      local current = mouse
      if not current then
        return
      end
      idle += dt
      local view = simulatorView()
      -- A mouse held still through a manipulation stays with it, however long the hold.
      local idled = idle > settings.idleTimeout and current.pointer.session == nil
      local resting = view == nil and (not settings.headset or idled)
      local head = if resting then nil else headPose()
      if not head then
        ray = nil
        if not withdrawn then
          withdrawn = true
          current.pointer:withdraw()
        end
        return
      end
      withdrawn = false
      local pose = cursor.pose(head, aim)
      local origin, direction = cursor.ray(pose)
      ray = { origin = origin, direction = direction }
      -- A frame without elapsed time cannot carry a rate, so its wheel distance waits for the next frame.
      local scrollX, scrollY = 0, 0
      if dt > 0 then
        scrollX, scrollY = wheelX / dt, wheelY / dt
        wheelX, wheelY = 0, 0
      end
      current.pointer:update({
        pose = pose,
        origin = origin,
        direction = direction,
        buttons = buttons.sample(held),
        grip = false,
        scrollX = scrollX,
        scrollY = scrollY,
        dt = dt,
      }, surfaceService:all())
    end,
  })

  -- The cursor draws with the controller feedback, after all scene and overlay UI, so a panel never hides it.
  frameService:onDraw(context, {
    phase = 'feedback',
    run = function(pass: Pass)
      local current, line = mouse, ray
      if not current or not line or current.pointer.dead or withdrawn then
        return
      end
      local pointer = current.pointer
      local hovered = pointer.hovered ~= nil
      local distance = if hovered and pointer.distance then pointer.distance else settings.distance
      -- The cursor takes the colours the controller beams take: muted ink, and the accent over a surface.
      local colors = themes:current().colors
      local color = if hovered then settings.hoverColor or colors.accent else settings.color or colors.muted
      drawCursor(pass, line.origin + line.direction * distance, distance * settings.cursorAngle, color)
    end,
  })
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/mouse-pointer',
  requires = required,
  schema = config.schema,
  init = init,
}
