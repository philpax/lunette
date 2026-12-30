-- Where and when the mouse and the keyboard open the wrist menu's list, for a user without a wrist to look at: a
-- secondary click on empty space brings it to the cursor, the menu binding brings it in front of the user, and a primary
-- click on empty space puts a list that was brought so away.
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'
local registrations = require '@lunette-plugins/input/binding-registrations'

local cursorOpening = {}

-- Where the cursor was at a click, in runtime space.
export type Click = {
  read head: vector,
  read point: vector,
}

export type Handlers = {
  read open: (Click) -> (),
  read dismiss: () -> (),
  read summon: () -> (),
  -- Metres from the head to the top-left corner of the list, when the surface is a list that stands where a click or
  -- the binding brought it.
  read cornerDepth: (interaction.Surface) -> number?,
}

-- LÖVR's number for the secondary button.
local SECONDARY = 2
-- The mouse motion within which a press and its release are a click and not a drag. In the window, where a drag turns the
-- simulator's head, a unit is a pixel. A captured mouse reports counts, many to the millimetre, and a drag over empty
-- space does nothing there, so a hand that slips during the click still clicks.
local CLICK_TRAVEL: { [frame.InputSource]: number } = { window = 8, capture = 80 }
-- Metres of depth for a cursor that reports none, and the limits of the depth that a list opens at.
local DEFAULT_DEPTH = 1.2
local NEAREST, FARTHEST = 0.6, 8
-- Metres ahead of the head at which the menu binding opens the list, or nearer where a panel stands before that.
local AHEAD = 1.5
-- The widest angle from the line of sight at which a list that stands somewhere counts as in view.
local IN_VIEW = math.rad(35)
-- The share of the cursor's depth at which the list opens, so it stands before panels at that depth.
local BEFORE = 0.9

local function specs(summon: () -> ()): { bindings.Spec }
  return {
    {
      name = 'open-at-cursor',
      title = 'Open the menu here',
      description = "Opens the wrist menu's list at the mouse cursor.",
      context = 'always',
      keyboardMouse = {
        label = 'Secondary click on empty space',
        inputs = { { kind = 'mouse', controls = { 'secondary' }, gestures = { 'tap' }, surfaces = { 'empty' } } },
      },
    },
    {
      name = 'summon',
      title = 'Open the menu',
      description = "Opens the wrist menu's list in front of the user with keyboard focus on its first action, and "
        .. 'closes it while it has keyboard focus.',
      context = 'always',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'm' }, modifiers = { 'lunette' } } } },
      run = function(_press: bindings.Press): ()
        summon()
      end,
    },
  }
end

-- The head's line of sight, in the frame of its pose.
function cursorOpening.sight(head: Mat4): vector
  local x, y, z = head:mul(0, 0, -1, 0)
  return vector.normalize(vector.create(x, y, z))
end

-- The pose of a list ahead of the head, upright and facing it, before a panel at the distance `clear` on the line of
-- sight. The head's pose and the answer are in the workspace frame.
function cursorOpening.ahead(head: Mat4, clear: number?): Mat4
  local sight = cursorOpening.sight(head)
  local depth = math.clamp((clear or math.huge) * BEFORE, NEAREST, AHEAD)
  local at = vector.create(head:getPosition()) + sight * depth
  local yaw, pitch = math.atan2(-sight.x, -sight.z), math.asin(math.clamp(sight.y, -1, 1))
  return lovr.math.newMat4():translate(at):rotate(yaw, 0, 1, 0):rotate(pitch, 1, 0, 0)
end

-- Whether a list at the pose is near the head's line of sight.
function cursorOpening.inView(head: Mat4, pose: Mat4): boolean
  local toward = vector.create(pose:getPosition()) - vector.create(head:getPosition())
  return vector.magnitude(toward) > 1e-6 and vector.angle(toward, cursorOpening.sight(head)) <= IN_VIEW
end

-- The pose of a panel of this size, upright and facing the head, with its top-left corner at the given point. The
-- points and the pose are in the workspace frame. Nearly straight above or below the head, where no upright panel does
-- both, the corner stays at the point.
function cursorOpening.pose(head: vector, corner: vector, width: number, height: number): Mat4
  local offset = corner - head
  local across, down = width / 2, height / 2
  -- The corner is off the centre within the panel's plane, which is at right angles to the line of sight to the centre.
  local distance = math.sqrt(math.max(vector.dot(offset, offset) - across * across - down * down, 1e-6))
  local rise = math.clamp(offset.y / math.sqrt(distance * distance + down * down), -1, 1)
  local pitch = math.clamp(math.asin(rise) - math.atan2(down, distance), -math.pi / 2, math.pi / 2)
  local forward = distance * math.cos(pitch) - down * math.sin(pitch)
  local yaw = math.atan2(-offset.x, -offset.z) - math.atan2(across, forward)
  local x, y, z = lovr.math.newMat4():rotate(yaw, 0, 1, 0):rotate(pitch, 1, 0, 0):mul(across, -down, 0, 0)
  local centre = corner + vector.create(x, y, z)
  return lovr.math.newMat4():translate(centre):rotate(yaw, 0, 1, 0):rotate(pitch, 1, 0, 0)
end

-- Registers the bindings and calls the handlers for the mouse's clicks on empty space. `open` runs at the release, in
-- the scene phase before the handlers of a later order.
function cursorOpening.watch(
  context: plugin.Context,
  interactionService: interaction.Service,
  frameService: frame.Service,
  handlers: Handlers
): ()
  -- The secondary press that may yet be a click, and the mouse's travel since the button went down.
  local pressed: Click? = nil
  local released = false
  local source: frame.InputSource = 'window'
  local travel, farthest = vector.zero, 0
  -- The depth of the list that the cursor was on last, until it is on something else or the wheel moves it. The cursor
  -- keeps the depth of what it leaves, so a list that opened before that depth would come nearer each time.
  local again: number? = nil

  local bound = registrations.connect(context, 'desktop/menu/bindings', specs(handlers.summon))

  -- A release can arrive before the update that finds the press over empty space, so both wait for the scene phase.
  frameService:onMouse(context, {
    run = function(event: frame.HostMouseEvent): ()
      if event.kind == 'press' and event.button == SECONDARY then
        pressed, released, source, travel, farthest = nil, false, event.source, vector.zero, 0
      elseif event.kind == 'release' and event.button == SECONDARY then
        released = true
      elseif event.kind == 'move' and not released then
        travel += vector.create(event.dx, event.dy, 0)
        farthest = math.max(farthest, vector.magnitude(travel))
      elseif event.kind == 'wheel' and interactionService:under 'mouse' == nil then
        again = nil
      end
    end,
  })

  interactionService:onEdge(context, {
    run = function(_pointer: interaction.Pointer, _input: interaction.Input, _edge: interaction.Edge): () end,
    miss = function(pointer: interaction.Pointer, input: interaction.Input, missed: interaction.Miss): ()
      -- With a modifier the click is a gesture of its own.
      local modifiers = bound:modifiers()
      if pointer.kind ~= 'mouse' or (modifiers ~= nil and next(modifiers) ~= nil) then
        return
      end
      if missed.secondary and bound:applies('open-at-cursor', 'keyboardMouse') then
        local depth = again or math.clamp((input.depth or DEFAULT_DEPTH) * BEFORE, NEAREST, FARTHEST)
        pressed = { head = input.origin, point = input.origin + input.direction * depth }
      elseif missed.primary then
        handlers.dismiss()
      end
    end,
  })

  frameService:onUpdate(context, {
    phase = 'scene',
    run = function(_dt: number): ()
      local under = interactionService:under 'mouse'
      if under then
        again = handlers.cornerDepth(under.panel)
      end
      local click = pressed
      if click and released then
        pressed = nil
        if farthest < CLICK_TRAVEL[source] then
          handlers.open(click)
        end
      end
    end,
  })
end

return cursorOpening
