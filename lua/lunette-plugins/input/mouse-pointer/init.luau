-- Drives one interaction pointer, the mouse cursor, from the mouse, through host input capture or the desktop window.
-- The cursor is fixed in the world: its ray starts at the head and passes through a point that mouse motion turns about
-- the head, by the same angle on a panel and off panels. In the desktop simulator the ray passes through the window's
-- own cursor. The pointer and its seat are made at the first movement, so a session without a mouse has no
-- extra seat and draws no cursor. The plugin also runs relative mouse mode, and shows at the cursor when the leader has
-- armed lunette and when a key went nowhere.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local accessibility = require '@lunette-contracts/accessibility'
local bindings = require '@lunette-contracts/bindings'
local focus = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'
local surfaces = require '@lunette-contracts/surfaces'
local theme = require '@lunette-contracts/theme'
local clientPixels = require '@lunette-plugins/graphics/client-pixels'
local picking = require '@lunette-plugins/interaction/picking'
local registrations = require '@lunette-plugins/input/binding-registrations'
local projection = require '@lunette-plugins/manipulation/cursor-projection'
local follower = require '@lunette-plugins/session/workspace-frame-follower'
local config = require '@self/config'
local appearance = require '@self/private/appearance'
local beacon = require '@self/private/beacon'
local buttons = require '@self/private/buttons'
local hint = require '@self/private/hint'
local image = require '@self/private/image'
local model = require '@self/private/model'
local mouseSeat = require '@self/private/mouse'
local readout = require '@self/private/readout'
local relativeMode = require '@self/private/relative-mode'
local specs = require '@self/private/specs'
local window = require '@self/private/window'

export type Config = config.Config
export type Settings = config.Settings

-- The ray of the latest pointing update, the cursor's point on it, the head that the cursor is drawn for, and the scene
-- that update read, whose panels the cursor draws over.
type Ray = {
  read origin: vector,
  read direction: vector,
  read point: vector,
  read head: vector,
  read scene: model.Scene,
}

local required: plugin.Declaration = {
  frame.capability,
  focus.capability,
  interaction.capability,
  surfaces.capability,
  theme.capability,
}

-- The seconds that a wheel movement delivered ahead of the next update counts as.
local WHEEL_TIME = 1e-3

local function headPose(): Mat4?
  local headset = lovr.headset
  if not headset or not headset.isTracked 'head' then
    return nil
  end
  local x, y, z, angle, ax, ay, az = headset.getPose 'head'
  return lovr.math.newMat4():translate(x, y, z):rotate(angle, ax, ay, az)
end

local function forwardOf(head: Mat4): vector
  local x, y, z = head:mul(0, 0, -1, 0)
  return vector.normalize(vector.pack(x, y, z))
end

local function init(context: plugin.Context, settings: Settings): ()
  local frameService: frame.Service = context:require(frame.capability)
  local surfaceService: surfaces.Service = context:require(surfaces.capability)
  local themes = context:require(theme.capability)
  local interactionService: interaction.Service = context:require(interaction.capability)
  local frames = follower.follow(context, 'desktop/mouse-pointer/workspace-frame')

  local cursor = model.new({ yaw = 0, pitch = 0 }, settings.distance)
  local pendingX, pendingY = 0, 0
  local held = buttons.new()
  local wheelX, wheelY = 0, 0
  local depthSteps = 0
  local seat = mouseSeat.seat(context)
  local mouse: mouseSeat.Mouse? = nil
  local ray: Ray? = nil
  -- Whether the pointer is withdrawn, as while the head is untracked, and whether the cursor is only hidden, with its
  -- hover, after a while without mouse input in a headset session.
  local withdrawn, hidden = false, false
  local idle = 0
  -- Whether the user has moved the mouse since the last pointing update.
  local moved = false
  -- The source of the latest mouse input.
  local latest: frame.InputSource = 'window'
  -- The simulator's window cursor: its aim at the last movement and the head pose it was aimed from, the cursor's
  -- offset from it after the two part, whether the plugin holds the window in relative mode for a manipulation, and
  -- whether the cursor has moved away from the window's cursor since its last movement.
  local windowAim: window.Aim? = nil
  local aimHead: Mat4? = nil
  local offset: window.Aim? = nil
  local relative = false
  local diverged = false
  -- The manipulation that the mouse drives, and where in the workspace frame the cursor's ray starts until it ends.
  local keepReleasedDepth = false
  local steadied: { read session: interaction.Session, read start: vector }? = nil
  -- The latest manipulation that the mouse drove while Shift was up.
  local released: interaction.Session? = nil
  -- The cursor where relative mouse mode started, where it shows again when the mode ends.
  local saved: model.Cursor? = nil
  -- A scene computes each surface's panel geometry once, so the steps of one update share it.
  local function scene(head: vector): model.Scene
    local current = frames:current()
    local panels: { [model.Surface]: projection.Panel | false } = {}
    return {
      head = head,
      frame = current,
      panel = function(surface: model.Surface): projection.Panel?
        local known = panels[surface]
        if known ~= nil then
          return known or nil
        end
        local made = projection.panelOf(surface, current)
        panels[surface] = if made then made else false
        return made
      end,
    }
  end

  -- Whether the mouse drives a manipulation now.
  local function driving(): boolean
    local current = mouse
    return current ~= nil and not current.pointer.dead and current.pointer.session ~= nil
  end

  -- Where the cursor's ray starts, in runtime space: at the head, or where the head was as the manipulation that the mouse
  -- drives began. The target follows the ray, and a head moves by centimetres as the user breathes or looks aside, which
  -- the user does not mean for the target. The cursor's point stays where it is when the manipulation ends.
  local function rayStart(head: Mat4): vector
    local here = vector.pack(head:getPosition())
    local current = mouse
    local session = if current and not current.pointer.dead then current.pointer.session else nil
    local before = steadied
    if before and before.session == session then
      return frames:pointToRuntime(before.start)
    end
    local start = here
    if before then
      keepReleasedDepth = session == nil
      model.reseat(cursor, scene(frames:pointToRuntime(before.start)), scene(here))
    elseif ray then
      -- The update that began the manipulation gave it this ray.
      start = ray.origin
    end
    steadied = if session then { session = session, start = frames:pointToFrame(start) } else nil
    return if session then start else here
  end

  local relativeMouse: relativeMode.RelativeMode
  local swallowedHint = hint.new()
  local finding = beacon.new()
  -- Whether the leader had armed lunette at the last update.
  local wasArmed = false
  local comfort = plugin.connectOptional(context, 'desktop/mouse-pointer/accessibility', accessibility.capability)

  -- A visibility change can move a surface beneath a still cursor without sending a pointing update.
  local function resting(fresh: boolean?): (model.Surface?, number?, number?)
    if ray and fresh then
      local hit, x, y = picking.pick(surfaceService:all(), ray.origin, ray.direction, math.huge)
      return hit, x, y
    end
    if not hidden then
      return nil, nil, nil
    end
    local head = headPose()
    if not head then
      return nil, nil, nil
    end
    local origin = rayStart(head)
    local outward = model.point(cursor, scene(origin)) - origin
    if vector.magnitude(outward) < 1e-9 then
      return nil, nil, nil
    end
    local hit, x, y = picking.pick(surfaceService:all(), origin, vector.normalize(outward), math.huge)
    return hit, x, y
  end

  local function aimForward(): ()
    local head = headPose()
    if head then
      model.aim(cursor, scene(rayStart(head)), forwardOf(head))
    end
  end

  local function recenter(): ()
    aimForward()
    idle = 0
    -- In the simulator the window's cursor stays where it is, so the cursor keeps its offset from it.
    diverged = mouse ~= nil
  end

  local function ensureMouse(): ()
    if not mouse then
      mouse = mouseSeat.new(context, seat, settings, resting)
      aimForward()
    end
  end

  -- Shows where the cursor is. A cursor that hid while idle shows again.
  local function find(): ()
    if relativeMouse:active() then
      return
    end
    ensureMouse()
    beacon.start(finding)
  end

  local bound: registrations.Set
  -- Whether the cursor carries a drag payload: the plugin that carries it holds the payload context, in which the
  -- depth binding applies.
  local function carrying(): boolean
    return bound:connected() and bound:applies('depth', 'keyboardMouse')
  end

  bound = registrations.connect(
    context,
    'desktop/mouse-pointer/bindings',
    specs.list {
      recenter = function(_press: bindings.Press): ()
        recenter()
      end,
      find = function(_press: bindings.Press): ()
        find()
      end,
      startRelative = function(_press: bindings.Press): ()
        local current = mouse
        if current and not current.pointer.dead then
          local under = interactionService:under 'mouse'
          relativeMouse:start(if under then under.panel else nil, current.pointer)
        end
      end,
      onMirror = function(): boolean
        local under = interactionService:under 'mouse'
        return under ~= nil and under.panel.kind == 'monitor'
      end,
      driving = function(): boolean
        local current = mouse
        return current ~= nil and current.pointer.session ~= nil
      end,
    },
    {
      claims = {
        keys = function(): bindings.Claim?
          return if relativeMouse:active() then 'host' else nil
        end,
        mouse = function(): bindings.Claim?
          return if relativeMouse:active() then 'host' else nil
        end,
      },
      swallowed = function(): ()
        hint.start(swallowedHint)
      end,
      -- The leader is lunette's in relative mouse mode too, where it ends the mode and does nothing else.
      spendsLeader = function(): boolean
        local ends = relativeMouse:active()
        relativeMouse:stop()
        return ends
      end,
    }
  )

  -- The unmodified wheel changes the cursor depth over empty space.
  local function reaching(): boolean
    local held = if bound:applies('reach', 'keyboardMouse') then bound:modifiers() else nil
    if not held then
      return false
    end
    for _, down in held do
      if down then
        return false
      end
    end
    return true
  end

  -- The fraction of the cursor's speed that applies now: the precision fraction while the modifier is held during a
  -- manipulation that the mouse drives, and all of it otherwise. A Shift that chose the manipulation is held for that,
  -- so it slows the cursor once the user has let go of it and presses it again.
  local function precision(): number
    if not driving() or not bound:applies('precision', 'keyboardMouse') then
      return 1
    end
    local shift = frameService:isKeyDown 'lshift' or frameService:isKeyDown 'rshift'
    local session = (mouse :: mouseSeat.Mouse).pointer.session :: interaction.Session
    if not shift then
      released = session
      return 1
    end
    return if session.chosenBy == 'shift' and released ~= session then 1 else settings.precision
  end

  relativeMouse = relativeMode.new(context, {
    started = function(): ()
      finding.showing = false
      saved = model.copy(cursor)
      pendingX, pendingY, wheelX, wheelY, depthSteps = 0, 0, 0, 0, 0
      -- The mode takes the releases of the buttons held now, so the pointer forgets them.
      buttons.clear(held)
      moved = false
      local current = mouse
      if current and not current.pointer.dead then
        current.pointer:withdraw()
      end
      withdrawn, hidden = true, false
      ray = nil
    end,
    ended = function(): ()
      local restored = saved
      if restored then
        cursor.anchor, cursor.depth, cursor.last = restored.anchor, restored.depth, restored.last
      end
      saved = nil
      pendingX, pendingY, wheelX, wheelY, depthSteps = 0, 0, 0, 0, 0
      idle = 0
    end,
  })

  -- The simulator's window shows the head's view, so the ray passes through the window's cursor, except while the
  -- window holds the mouse in relative mode. During a manipulation that the mouse drives the plugin holds that mode
  -- itself, and the motion turns the cursor as captured motion does, so the precision modifier slows it; another holder
  -- turns the head, and the cursor stays where it is in the world.
  local function simulatorMove(event: frame.HostMouseEvent, view: window.View): ()
    if event.kind ~= 'move' then
      return
    end
    if relative then
      pendingX += event.dx
      pendingY += event.dy
      moved = moved or event.dx ~= 0 or event.dy ~= 0
      return
    end
    if lovr.system.getMouseMode() == 'relative' then
      return
    end
    local width, height = lovr.system.getWindowDimensions()
    local head = headPose()
    if width <= 0 or height <= 0 or not head then
      return
    end
    moved = moved or event.dx ~= 0 or event.dy ~= 0
    local through = window.aimAt(event.x, event.y, width, height, view)
    local origin = rayStart(head)
    local current = scene(origin)
    -- The offset is relative to the head, so after the head moves without the mouse, as the simulator's own controls
    -- move it, the cursor keeps its place in the world and takes a new offset.
    local aimedFrom = aimHead
    if aimedFrom and not window.samePose(aimedFrom, head) then
      diverged = true
    end
    if diverged then
      local here = model.point(cursor, current) - origin
      offset = if vector.magnitude(here) > 1e-9 then window.offset(through, window.aimOf(head, here)) else nil
      diverged = false
    else
      local last, shift = windowAim, offset
      if last and shift then
        offset = window.converge(shift, last, through)
      end
    end
    windowAim, aimHead = through, head
    local shift = offset
    model.aim(cursor, current, window.directionOf(head, if shift then window.add(through, shift) else through))
  end

  frameService:onMouse(context, {
    run = function(event: frame.HostMouseEvent)
      local view = window.view()
      if event.source == 'window' and not view and not settings.headset then
        return
      end
      if relativeMouse:mouse(event) then
        return
      end
      idle = 0
      latest = event.source
      if event.kind == 'move' then
        ensureMouse()
        if event.source == 'window' and view then
          simulatorMove(event, view)
        else
          -- Captured positions are motion summed since capture started, so only the movement counts. The motion moves
          -- the cursor away from the simulator window's cursor.
          pendingX += event.dx
          pendingY += event.dy
          moved = moved or event.dx ~= 0 or event.dy ~= 0
          diverged = true
        end
      elseif event.kind == 'press' then
        -- A button before the first movement reaches no pointer, and its latched press would otherwise click at the
        -- first movement.
        local current = mouse
        if not current then
          return
        end
        local button = buttons.fromNumber(event.button)
        if button then
          buttons.press(held, button, event.source)
        end
      elseif event.kind == 'release' then
        local button = buttons.fromNumber(event.button)
        if button and mouse then
          buttons.release(held, button)
        end
      elseif mouse then
        if carrying() then
          depthSteps += event.dy
        else
          wheelX += event.dx
          wheelY += event.dy
        end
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

  -- The plugin holds the window in relative mode only during a manipulation that the window's mouse drives in the
  -- simulator, and hands it back when the manipulation ends or the plugin stops.
  local function holdRelative(view: window.View?): ()
    local wanted = view ~= nil and latest == 'window' and driving()
    if wanted and not relative and lovr.system.getMouseMode() ~= 'relative' then
      lovr.system.setMouseMode 'relative'
      relative = true
    elseif not wanted and relative then
      lovr.system.setMouseMode 'normal'
      relative = false
      diverged = true
    end
  end
  context:effect(function(): () -> ()
    return function(): ()
      if relative then
        relative = false
        lovr.system.setMouseMode 'normal'
      end
    end
  end)

  -- Hides the cursor and its hover, and nothing else: keyboard focus stays, and the next button, wheel, or chord acts on
  -- what lies under the cursor at once.
  local function hide(current: mouseSeat.Mouse): ()
    ray = nil
    if not hidden then
      hidden = true
      current.pointer:hover(nil)
    end
  end

  local function withdraw(current: mouseSeat.Mouse): ()
    ray, hidden = nil, false
    if not withdrawn then
      withdrawn = true
      current.pointer:withdraw()
    end
  end

  -- Picking follows the latest scene geometry, as the controller rays do. The ray passes through no gain pipeline and no
  -- trigger lock, because a mouse does not move when its button is pressed.
  local function update(dt: number): ()
    hint.advance(swallowedHint, dt)
    local current = mouse
    if not current or relativeMouse:active() then
      return
    end
    -- A cursor that the user had to look for stays for the whole of its time once the rings have gone.
    idle = if finding.showing then 0 else idle + dt
    local view = window.view()
    -- A mouse held still through a manipulation, a held button, or a carried payload keeps the cursor, however long
    -- the hold, because the user still uses it.
    local idled = idle > settings.idleTimeout
      and current.pointer.session == nil
      and not buttons.holding(held)
      and not carrying()
    local head = headPose()
    if not head then
      withdraw(current)
      holdRelative(view)
      return
    end
    withdrawn = false
    if view == nil and idled then
      hide(current)
      return
    end
    hidden = false
    local origin = rayStart(head)
    local here = scene(origin)
    -- A manipulation moves its target with the cursor, and a carried payload sits at the cursor's depth, so the
    -- cursor is held as a direction for both.
    local holding = driving() or carrying()
    if holding then
      model.detach(cursor, here)
    end
    local turn = settings.speed * precision()
    model.move(cursor, pendingX * turn, pendingY * turn, here)
    pendingX, pendingY = 0, 0
    local function push(steps: number): ()
      local tuning = current.pointer.tuning
      local wanted = cursor.depth * math.exp(steps * settings.pushScale)
      model.setDepth(cursor, math.clamp(wanted, tuning.reachMinimum, tuning.reachMaximum))
    end
    if depthSteps ~= 0 then
      push(depthSteps)
      depthSteps = 0
    end
    local point = model.point(cursor, here)
    local outward = point - origin
    local direction = if vector.magnitude(outward) > 1e-9 then vector.normalize(outward) else forwardOf(head)
    local offered = surfaceService:all()
    if moved or wheelX ~= 0 or wheelY ~= 0 then
      keepReleasedDepth = false
    end
    if not holding then
      local hit, _, _, distance = picking.pick(offered, origin, direction, math.huge)
      if not keepReleasedDepth or buttons.holding(held) then
        model.reanchor(cursor, here, direction, hit, distance, buttons.holding(held))
      end
      -- The wheel goes no further, so it is not a refused gesture on a missing panel.
      if not hit and wheelY ~= 0 and reaching() then
        push(wheelY)
        wheelX, wheelY = 0, 0
      end
      point = model.point(cursor, here)
    end
    ray = {
      origin = origin,
      direction = direction,
      point = point,
      head = vector.pack(head:getPosition()),
      scene = here,
    }
    -- A frame without elapsed time cannot carry a rate, so its wheel distance waits for the next frame.
    local scrollX, scrollY = 0, 0
    if dt > 0 then
      scrollX, scrollY = wheelX / dt, wheelY / dt
      wheelX, wheelY = 0, 0
    end
    local toward = point - vector.pack(head:getPosition())
    local apart = if vector.magnitude(toward) > 1e-9 then vector.angle(toward, forwardOf(head)) else 0
    -- The line that says that the leader waits stands at the cursor, so a user who cannot see it is led there.
    local armed = bound:armed()
    if armed and not wasArmed and apart > beacon.VIEW then
      beacon.start(finding)
    end
    wasArmed = armed
    beacon.advance(finding, dt, apart)
    local pose = projection.pose(here.frame, origin, projection.fromRuntime(here.frame, direction))
    local wasMoved = moved
    moved = false
    current.pointer:update({
      pose = pose,
      origin = origin,
      direction = direction,
      depth = vector.magnitude(point - origin),
      buttons = buttons.sample(held),
      grip = false,
      scrollX = scrollX,
      scrollY = scrollY,
      dt = dt,
      moved = wasMoved,
    }, offered)
    if not holding and driving() then
      -- The sample that crosses the grab dead zone can move its panel before the next update.
      model.aim(cursor, here, direction)
      model.setDepth(cursor, vector.magnitude(point - origin))
    end
    holdRelative(view)
  end
  frameService:onUpdate(context, { phase = 'pointing', run = update })

  -- Motion, buttons, and the wheel wait for the next update, so a key that follows them in the same frame would go where
  -- the cursor was, or change the modifiers that they were used with. They are delivered before such a key instead, a
  -- click as its press and then its release.
  frameService:onBeforeKey(context, {
    run = function(): ()
      local wheeled = wheelX ~= 0 or wheelY ~= 0
      if not moved and not buttons.waiting(held) and not wheeled then
        return
      end
      local clicked = buttons.clicked(held)
      update(if wheeled then WHEEL_TIME else 0)
      if clicked then
        update(0)
      end
    end,
  })

  -- A client's cursor image draws through the client-pixel shaders, and its quad is the plugin's until it stops.
  local shaders = clientPixels.shaders(context, function(): boolean
    return true
  end)
  local picture = image.new()
  context:effect(function(): () -> ()
    return function(): ()
      image.release(picture)
    end
  end)

  -- The cursor draws with the controller feedback, after all scene and overlay UI, so a panel never hides it. What it
  -- draws follows the appearance policies, except during a manipulation, which neither a client's cursor nor the host
  -- cursor follows, so the lunette cursor shows then.
  frameService:onDraw(context, {
    phase = 'feedback',
    run = function(pass: Pass)
      local current, line = mouse, ray
      if not current or not line or current.pointer.dead or withdrawn or relativeMouse:active() then
        return
      end
      local pointer = current.pointer
      local hovered = pointer.hovered
      local shown = if pointer.session == nil
        then appearance.shown(settings, hovered, current.seat)
        else appearance.LUNETTE
      if shown.kind == 'none' then
        return
      elseif shown.kind == 'image' then
        local panel = if hovered then line.scene.panel(hovered) else nil
        local scale = if panel then panel.pixel else projection.SURFACE_PIXEL
        local up: vector = vector.pack(0, 1, 0)
        if panel then
          local ux, uy, uz = panel.pose:mul(0, 1, 0, 0)
          up = vector.pack(ux, uy, uz)
        end
        image.draw(picture, pass, shown.image, line.point, line.head, scale, up, shaders)
        return
      end
      local distance = vector.magnitude(line.point - line.head)
      -- The cursor takes the colours the controller beams take: muted ink, and the accent over a surface.
      local colors = themes:current().colors
      local color = if hovered then settings.hoverColor or colors.accent else settings.color or colors.muted
      appearance.draw(
        pass,
        line.point,
        distance * settings.cursorAngle,
        color,
        distance * settings.outlineAngle,
        settings.outlineColor or colors.surface
      )
    end,
  })

  frameService:onDraw(context, {
    phase = 'feedback',
    order = 1,
    run = function(pass: Pass)
      local line = ray
      local head = if finding.showing and line and not withdrawn and not relativeMouse:active() then headPose() else nil
      if line and head then
        local connection = comfort()
        local still = connection ~= nil and connection.service.settings:get().reducedMotion
        beacon.draw(finding, pass, head, line.point, themes:current().colors, still)
      end
    end,
  })

  frameService:onDraw(context, {
    phase = 'feedback',
    order = 1,
    run = function(pass: Pass)
      local text = if bound:armed() then readout.armed(bound:modifier()) else hint.text(swallowedHint)
      local head = if text then headPose() else nil
      if text and head then
        local line = if withdrawn or relativeMouse:active() then nil else ray
        readout.draw(pass, head, if line then line.point else nil, text, themes:current().colors)
      end
    end,
  })
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/mouse-pointer',
  requires = required,
  schema = config.schema,
  init = init,
}
