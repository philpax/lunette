-- Moves a target with a pointing interactor through a manipulation session under the facing policy. A grip on a
-- grabbable surface, the primary control on a surface that answers `triggerGrabs`, or a mouse gesture with the
-- lunette modifier starts the session, and the release commits it. The mouse wheel with the lunette modifier changes
-- the depth or the scale of the panel under the cursor through a coalescing session. See README.md.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local bindings = require '@lunette-contracts/bindings'
local frameContract = require '@lunette-contracts/frame'
local laser = require '@lunette-contracts/laser'
local selectionContract = require '@lunette-contracts/selection'
local workspaces = require '@lunette-contracts/workspaces'
local primary = require '@self/private/primary'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local registrations = require '@lunette-plugins/input/binding-registrations'
local facing = require '@lunette-plugins/manipulation/facing'
local config = require '@self/config'
local specs = require '@self/private/specs'
local hold = require '@self/private/hold'
local pair = require '@self/private/pair'
local mouse = require '@self/private/mouse'
local face = require '@self/private/face'
local controls = require '@self/private/controls'
local wheel = require '@self/private/wheel'

type Pointer = interaction.Pointer
type Session = interaction.Session
type Control = interaction.SessionControl
type Surface = interaction.Surface
type Target = interaction.Target
type Gesture = interaction.RefusedAction
-- The part of an edge or a miss that says what the pointer pressed.
type Pressed = { read primary: boolean, read secondary: boolean, read scroll: boolean }

export type Config = config.Config
export type Settings = config.Settings

-- What keeps the grab: the grip, the primary control, which is a controller's trigger, a hand's pinch, or the mouse's
-- primary button, or the mouse's secondary button for a rotate drag.
type Holding = 'grip' | 'primary' | 'secondary'

-- Whether the target was within arm's reach at the start, which chooses the interactor pose that the grab follows.
type Reach = 'within' | 'beyond'

-- How one interactor holds the target: its latest pose in the workspace frame, and either the hold that the target
-- follows, the pair that scales it against its partner, or the cursor direction of a rotate drag with the pose that
-- the drag has turned the target to. The drag turns its own pose rather than the target's, so an assist that snaps the
-- target does not hold back the next small turn.
type Hand = {
  holding: Holding,
  pose: Mat4,
  controls: controls.State,
  hold: hold.Hold?,
  pair: pair.Pair?,
  partner: Pointer?,
  direction: vector?,
  turned: Mat4?,
  -- The pose that a turn in place has reached, before any rounding, while the turn lasts.
  free: Mat4?,
}

-- A grab's control, which only this plugin holds, and how each of its interactors holds the target. Reach is decided
-- once, at the start, so the gain does not change during the motion. `homer` is the ratio of a pinched target's
-- distance from the head to the hand's at the start of a pinch beyond reach. `pose` and `width` are what the grab last
-- proposed, or the target's state at the start, before any assist moved it: a rebase or a second hand starts from them,
-- never from the target's state, so a snap does not hold the target.
type Grab = {
  control: Control,
  kind: interaction.InteractorKind,
  pose: Mat4?,
  width: number?,
  hands: { [Pointer]: Hand },
  reach: Reach,
  homer: number?,
  rotate: boolean,
}

local UP = vector.pack(0, 1, 0)

local METHODS: { [interaction.InteractorKind]: bindings.Method } = {
  controller = 'controllers',
  hand = 'hands',
  mouse = 'keyboardMouse',
}

local function offered(surfaces: { read [number]: Surface }, surface: Surface): boolean
  for index = 1, #surfaces do
    if surfaces[index] == surface then
      return true
    end
  end
  return false
end

local function attached(session: Session, pointer: Pointer): boolean
  for _, interactor in session.interactors do
    if interactor == pointer then
      return true
    end
  end
  return false
end

local function forward(pose: Mat4): vector
  local x, y, z = pose:mul(0, 0, -1, 0)
  return vector.normalize(vector.pack(x, y, z))
end

local function init(context: plugin.Context, settings: Settings): ()
  local service: interaction.Service = context:require(interaction.capability)
  local frames: frameContract.Service = context:require(frameContract.capability)
  local bound = registrations.connect(context, 'desktop/grab/bindings', specs)
  local connected = plugin.connectOptional(context, 'desktop/grab/laser', laser.capability)
  local function lasers(): laser.Service?
    local connection = connected()
    return if connection then connection.service else nil
  end
  local spaces = plugin.connectOptional(context, 'desktop/grab/workspaces', workspaces.capability)
  -- Tells one grab's history entry from the next.
  local serial = 0
  local selectionConnection = plugin.connectOptional(context, 'desktop/grab/selection', selectionContract.capability)
  local function selection(): selectionContract.Service?
    local connection = selectionConnection()
    return if connection then connection.service else nil
  end
  local function applies(binding: string, pointer: Pointer): boolean
    return bound:applies(binding, METHODS[pointer.kind] or 'controllers')
  end
  -- Targets are posed in the workspace frame, and the head and the interactors are tracked in runtime space, so both
  -- are converted. A frame change cancels every session, so a hold never spans two frames. In the frame, up is +Y.
  local frameRevision = 0
  local frame = workspaceFrame.follow(context, 'desktop/grab/workspace-frame', function(_kind: workspaceFrame.Kind): ()
    frameRevision += 1
  end)
  -- A grab beyond reach follows the effective pose of the input's gain pipeline, and a grab within reach follows the
  -- interactor at full gain, with the precision modifier applied.
  local function poseOf(input: interaction.Input, reach: Reach): Mat4?
    local pose = if reach == 'within' then input.directPose or input.pose else input.pose
    return if pose then frame:toFrame(pose) else nil
  end
  local function head(): vector?
    local headset = lovr.headset
    if not headset or not headset.isTracked 'head' then
      return nil
    end
    local x, y, z, angle, ax, ay, az = headset.getPose 'head'
    return facing.position(frame:toFrame(lovr.math.newMat4(x, y, z, angle, ax, ay, az)))
  end
  -- What a target that an interactor holds at `pose` faces. The mouse's ray starts at the head, and stays there through a
  -- manipulation, so the head's own movement neither moves nor turns what the mouse holds.
  local function view(pointer: Pointer, pose: Mat4): hold.View
    return { head = if pointer.kind == 'mouse' then facing.position(pose) else head(), up = UP }
  end
  -- The bindings service counts the lunette modifier as held while the leader has armed it. Without the service, the
  -- frame's key state answers, which covers the desktop window and host input capture.
  local function held(): mouse.Held
    return bound:modifiers() or mouse.held(function(key: KeyCode): boolean
      return frames:isKeyDown(key)
    end)
  end

  -- Keyed by the session's read-only view, which `sessionOf` and a pointer's `session` answer.
  local grabs: { [Session]: Grab } = {}

  -- Holds the grab context for the input methods of the live grabs, so a controller grab leaves the mouse's bindings
  -- alone.
  local function holdContext(): ()
    local methods: { bindings.Method } = {}
    for _, grab in grabs do
      local method = METHODS[grab.kind]
      if method and not table.find(methods, method) then
        methods[#methods + 1] = method
      end
    end
    bound:hold('grab', methods)
  end

  -- Rebases a hand on the target's current pose, as held by the interactor at `at`, so a change of how it holds the
  -- target does not move the target.
  local function rebase(grab: Grab, pointer: Pointer, hand: Hand, mode: hold.Mode, at: Mat4): ()
    local pose = grab.pose
    local current = hand.hold
    if not pose then
      hand.hold = nil
    elseif current then
      hand.hold = hold.rebase(current, at, pose, view(pointer, at), mode)
    else
      hand.hold = hold.start(at, pose, view(pointer, at), mode, true)
    end
  end

  -- The last interactor's release commits; another's leaves the session with the rest.
  local function release(grab: Grab, pointer: Pointer): ()
    local control = grab.control
    if #control.session.interactors <= 1 then
      control:commit()
    elseif control:detach(pointer) then
      grab.hands[pointer] = nil
    end
  end

  -- The scale alone is proposed, so the pose does not pass the stages again and is not counted as changed. Two hands
  -- also turn the target, through the partner's hold, which proposes the pose.
  local function together(grab: Grab, pointer: Pointer, hand: Hand, start: pair.Pair): ()
    local session = grab.control.session
    local partner = hand.partner
    local partnerHand = if partner then grab.hands[partner] else nil
    if not partner or not partnerHand or not attached(session, partner) then
      -- The partner let go, so this hand continues as an ordinary grab from where the target is.
      hand.pair, hand.partner = nil, nil
      rebase(grab, pointer, hand, 'facing', hand.pose)
      return
    end
    local first, second = facing.position(partnerHand.pose), facing.position(hand.pose)
    local partnerHold = partnerHand.hold
    if pointer.kind == 'hand' and partnerHold then
      local turned, angle = pair.turn(start, first, second, UP)
      hand.pair = turned
      partnerHand.hold = hold.turn(partnerHold, partnerHand.pose, view(partner, partnerHand.pose), angle)
    end
    local width = pair.scale(start, first, second, pointer.tuning)
    if width then
      grab.width = width
      grab.control:propose { scale = width }
    end
  end

  -- The mouse's motion during a turn in place, in counts since the last update.
  local turnX, turnY = 0, 0

  local function turning(): boolean
    if not bound:applies('turn', 'keyboardMouse') or not frames:isKeyDown 'e' then
      return false
    end
    for _, grab in grabs do
      if grab.kind == 'mouse' and not grab.rotate then
        return true
      end
    end
    return false
  end

  -- Turns the target about its own centre where the user sees it, so a position that an assist snapped stays.
  local function turnInPlace(grab: Grab, hand: Hand): ()
    local before = hand.free
    local pose = before or grab.control.session.target:state().pose
    local x, y = turnX, turnY
    turnX, turnY = 0, 0
    if not pose then
      return
    end
    local free = if before then mouse.turn(pose, x, y, UP, settings.turnGain) else pose
    hand.free = free
    local snaps = frames:isKeyDown 'lshift' or frames:isKeyDown 'rshift'
    local shown = if snaps then mouse.square(free, math.rad(settings.turnStep)) else free
    grab.pose = shown
    grab.control:propose { pose = shown }
  end

  -- Turns the held target to face the user, from where the user sees it.
  local function faceUser(grab: Grab, pointer: Pointer, hand: Hand): ()
    local pose, eyes = grab.control.session.target:state().pose, head()
    local faced = if pose and eyes then face.pose(pose, eyes, UP) else nil
    if not faced then
      return
    end
    grab.pose = faced
    grab.control:propose { pose = faced }
    if hand.free then
      hand.free = faced
    else
      rebase(grab, pointer, hand, 'facing', hand.pose)
    end
  end

  local function rotateDrag(grab: Grab, hand: Hand): ()
    local direction = forward(hand.pose)
    local before = hand.direction
    hand.direction = direction
    local pose = hand.turned or grab.control.session.start.pose
    if before and pose then
      local turned = mouse.rotate(pose, before, direction, UP, settings.rotateGain)
      hand.turned, grab.pose = turned, turned
      grab.control:propose { pose = turned }
    end
  end

  -- `previous` is the interactor's pose at the last update, where a change of mode takes effect.
  local function carry(grab: Grab, pointer: Pointer, hand: Hand, input: interaction.Input, previous: Mat4): ()
    local rigid = hand.holding == 'grip'
      and pointer.kind == 'controller'
      and input.buttons.left == true
      and applies('rigid-follow', pointer)
    local before = hand.hold
    if before and rigid ~= (before.mode == 'rigid') then
      rebase(grab, pointer, hand, if rigid then 'rigid' else 'facing', previous)
    end
    local kept = hand.hold
    if not kept then
      return
    end
    local current: hold.Hold = kept
    local seen = view(pointer, hand.pose)
    local dt = input.dt or 0
    local depth, yaw = controls.axes(hand.controls, lasers(), pointer, input)
    if yaw ~= 0 and applies('yaw-axis', pointer) then
      -- The thumbstick turned right turns the target clockwise seen from above, as a knob turns.
      current = hold.turn(current, hand.pose, seen, -yaw * settings.yawSpeed * dt)
    end
    if depth ~= 0 and applies('depth-axis', pointer) then
      current = hold.push(current, depth, dt, pointer.tuning)
    end
    local moved: Mat4?
    current, moved = hold.follow(current, hand.pose, seen, pointer.tuning, dt, grab.homer)
    hand.hold = current
    if moved then
      grab.pose = moved
      grab.control:propose { pose = moved }
    end
  end

  local function onInput(
    control: Control,
    pointer: Pointer,
    input: interaction.Input,
    surfaces: { read [number]: Surface }
  ): ()
    local grab = grabs[control.session]
    local hand = if grab then grab.hands[pointer] else nil
    if not grab or not hand then
      return
    end
    local surface = control.session.target.surface
    local holding = if hand.holding == 'grip'
      then input.grip
      elseif hand.holding == 'secondary' then input.buttons.right == true
      else input.buttons.left == true
    if not holding or (surface ~= nil and not offered(surfaces, surface)) then
      release(grab, pointer)
      return
    elseif controls.cancelled(hand.controls, lasers(), pointer, applies('cancel', pointer), input.dt or 0) then
      control:cancel 'user'
      return
    end
    local pose = poseOf(input, grab.reach)
    if not pose then
      return
    end
    local previous = hand.pose
    hand.pose = pose
    local start = hand.pair
    if grab.rotate then
      rotateDrag(grab, hand)
    elseif start then
      together(grab, pointer, hand, start)
    elseif pointer.kind == 'mouse' and turning() then
      turnInPlace(grab, hand)
    else
      if hand.free then
        hand.free = nil
        rebase(grab, pointer, hand, 'facing', pose)
      end
      carry(grab, pointer, hand, input, previous)
    end
  end

  -- A second interactor scales the target against the first; without a separation or a width to scale, it holds the
  -- target as the first does.
  local function join(grab: Grab, pointer: Pointer, holding: Holding, pose: Mat4): ()
    if not grab.control:attach(pointer) then
      return
    end
    local session = grab.control.session
    local hand: Hand = { holding = holding, pose = pose, controls = controls.new() }
    local partner = session.interactors[1]
    local partnerHand = if partner and partner ~= pointer then grab.hands[partner] else nil
    local width = grab.width
    local started = if partnerHand and width
      then pair.start(facing.position(partnerHand.pose), facing.position(pose), width, UP, pointer.kind == 'hand')
      else nil
    grab.hands[pointer] = hand
    if started then
      hand.pair, hand.partner = started, partner
    else
      rebase(grab, pointer, hand, 'facing', pose)
    end
  end

  -- `effective` is the interactor's effective pose, and `direct` its pose at full gain.
  type Start = {
    read target: Target,
    read pointer: Pointer,
    read holding: Holding,
    read effective: Mat4,
    read direct: Mat4,
    read distance: number?,
    read mode: hold.Mode,
    read rotate: boolean,
  }

  local function start(given: Start): Grab?
    local pointer = given.pointer
    serial += 1
    local historyKey = 'desktop/grab/' .. serial
    local carried: workspaces.Carry? = nil
    local begun = service:begin(context, {
      target = given.target,
      interactor = pointer,
      historyKey = historyKey,
      -- The chords of the grab context, such as those that switch workspaces, belong to the bindings service.
      passKey = function(_control: Control, event: frameContract.HostKeyEvent): boolean
        return bound:runsIn('grab', event)
      end,
      onInput = onInput,
      onKey = function(control: Control, event: frameContract.HostKeyEvent): ()
        local grab = grabs[control.session]
        local hand = if grab then grab.hands[pointer] else nil
        if
          grab
          and hand
          and not grab.rotate
          and event.key == 'f'
          and not event.isRepeat
          and bound:applies('face', 'keyboardMouse')
        then
          faceUser(grab, pointer, hand)
        end
      end,
      onDetached = function(ended: Control, lost: Pointer): ()
        local current = grabs[ended.session]
        if current then
          current.hands[lost] = nil
        end
      end,
      onEnded = function(ended: Control, ending: interaction.Ending): ()
        grabs[ended.session] = nil
        holdContext()
        local held = carried
        carried = nil
        if held and ending.kind == 'commit' then
          held:commit(historyKey)
        elseif held then
          held:cancel()
        end
      end,
    })
    if not begun then
      return nil
    end
    -- The held panels follow the user through a switch of workspace.
    local connection = spaces()
    if connection then
      local surfaces: { Surface } = {}
      for _, member in given.target.members or { given.target } do
        if member.surface then
          surfaces[#surfaces + 1] = member.surface
        end
      end
      carried = connection.service:carry(connection.owner, surfaces)
    end
    local startPose = begun.session.start.pose
    local position = facing.position(given.direct)
    local distance = given.distance
      or (if startPose then vector.magnitude(facing.position(startPose) - position) else math.huge)
    local reach: Reach = if distance <= settings.reachThreshold then 'within' else 'beyond'
    local pose = if reach == 'within' then given.direct else given.effective
    local seen = view(pointer, pose)
    local homer: number? = nil
    local eyes = seen.head
    -- The hold places a pinched target from the pose it follows, so the ratio is taken from that pose, not from the
    -- direct pose that decided reach.
    if pointer.kind == 'hand' and reach == 'beyond' and eyes and startPose then
      local hand = vector.magnitude(facing.position(pose) - eyes)
      if hand > 1e-3 then
        homer = vector.magnitude(facing.position(startPose) - eyes) / hand
      end
    end
    local grab: Grab = {
      control = begun,
      kind = pointer.kind,
      pose = startPose,
      width = begun.session.start.scale,
      reach = reach,
      homer = homer,
      rotate = given.rotate,
      hands = {
        [pointer] = {
          holding = given.holding,
          pose = pose,
          controls = controls.new(),
          hold = if startPose and not given.rotate then hold.start(pose, startPose, seen, given.mode) else nil,
          direction = if given.rotate then forward(pose) else nil,
        },
      },
    }
    grabs[begun.session] = grab
    holdContext()
    return grab
  end

  local function take(given: Start): Grab?
    local target, pointer = given.target, given.pointer
    local existing = service:sessionOf(target)
    local grab = if existing and existing.target == target then grabs[existing] else nil
    if not grab then
      return start(given)
    end
    if not grab.rotate and given.holding ~= 'secondary' and applies('two-handed-scale', pointer) then
      join(grab, pointer, given.holding, if grab.reach == 'within' then given.direct else given.effective)
    end
    return if pointer.session then grab else nil
  end

  -- The target a grab or a wheel gesture on a hit acts on, or nil when the hit moves nothing that is offered.
  local function grabbed(pointer: Pointer, hit: Surface, edge: interaction.Edge): Target?
    local surface: Surface? = hit
    local redirect = hit.grabTarget
    if redirect then
      surface = redirect(hit)
      if pointer.dead or pointer.session then
        return nil
      end
    end
    return if surface and edge.offered(surface) then service:targetFor(surface) else nil
  end

  local function selectedGrab(target: Target?): Target?
    local selected = selection()
    if selected and target and selected:selected(target) then
      return selected:toolTarget() or target
    end
    return target
  end

  local function emptyGrab(origin: vector, rotate: boolean): Target?
    local selected = selection()
    if not selected then
      return nil
    end
    local target = selected:toolTarget()
    if target then
      return target
    end
    local members = selected:allTargets()
    if rotate then
      return service:groupTarget(members, head() or origin)
    end
    return if #members < 2 then members[1] else service:groupTarget(members)
  end

  local function primaryGesture(pointer: Pointer, pressed: Pressed): boolean?
    if pointer.kind ~= 'mouse' or not pressed.primary or not applies('grab', pointer) then
      return nil
    end
    local keys, modifier = held(), bound:modifier()
    if mouse.exactly(keys, { 'lunette' }, modifier) then
      return false
    elseif mouse.exactly(keys, { 'lunette', 'shift' }, modifier) then
      return true
    end
    return nil
  end

  local function secondaryGesture(pointer: Pointer, pressed: Pressed): boolean
    return pointer.kind == 'mouse'
      and pressed.secondary
      and applies('rotate', pointer)
      and mouse.exactly(held(), { 'lunette' }, bound:modifier())
  end
  local function wheelGesture(pointer: Pointer, pressed: Pressed): Gesture?
    if pointer.kind ~= 'mouse' or not pressed.scroll then
      return nil
    end
    local keys, modifier = held(), bound:modifier()
    if mouse.exactly(keys, { 'lunette', 'shift' }, modifier) and applies('scale', pointer) then
      return 'scale'
    elseif mouse.exactly(keys, { 'lunette' }, modifier) and applies('depth', pointer) then
      return 'move'
    end
    return nil
  end

  -- The cursor stays where it is during a turn in place, so the turn takes the mouse's motion before the cursor does.
  frames:onMouse(context, {
    phase = 'binding',
    run = function(event: frameContract.HostMouseEvent): boolean?
      if event.kind ~= 'move' or not turning() then
        return nil
      end
      turnX += event.dx
      turnY += event.dy
      return true
    end,
  })

  local wheelStep = wheel.new {
    service = service,
    owner = context,
    scaleStep = settings.scaleStep,
    origin = function(input: interaction.Input): vector?
      local pose = poseOf(input, 'beyond')
      return if pose then facing.position(pose) else nil
    end,
    scaling = function(): boolean
      return held().shift == true
    end,
  }

  local trackPress = primary.new {
    poseOf = poseOf,
    reachThreshold = settings.reachThreshold,
    frameRevision = function(): number
      return frameRevision
    end,
    click = function(surface: Surface?, additive: boolean): ()
      local selected = selection()
      if selected then
        selected:click(surface, additive)
      end
    end,
    drag = function(press: primary.Drag, input: interaction.Input): ()
      local hit, pointer = press.surface, press.pointer
      local target = if hit then selectedGrab(press.target) else emptyGrab(facing.position(press.effective), false)
      local grab = if target and not (hit and hit.transformLocked == true)
        then take {
          target = target,
          pointer = pointer,
          holding = 'primary',
          effective = press.effective,
          direct = press.direct,
          distance = press.distance,
          mode = 'facing',
          rotate = false,
        }
        else nil
      if not grab then
        service:refused(context, { action = 'move', target = target })
        return
      end
      -- Tracking consumes the crossing sample. Apply it relative to the pose at press time.
      local hand, pose = grab.hands[pointer], poseOf(input, grab.reach)
      if hand and pose then
        local previous = hand.pose
        hand.pose = pose
        carry(grab, pointer, hand, input, previous)
      end
      if input.buttons.left ~= true then
        release(grab, pointer)
      end
    end,
  }

  service:onEdge(context, {
    miss = function(pointer: Pointer, input: interaction.Input, missed: interaction.Miss): ()
      local additive = primaryGesture(pointer, missed)
      if additive ~= nil then
        trackPress { pointer = pointer, input = input, track = missed.trackPrimary, additive = additive }
      elseif secondaryGesture(pointer, missed) then
        local effective, direct = poseOf(input, 'beyond'), poseOf(input, 'within')
        local target = if effective then emptyGrab(facing.position(effective), true) else nil
        missed.consume()
        if
          not (
            target
            and effective
            and direct
            and take {
              target = target,
              pointer = pointer,
              holding = 'secondary',
              effective = effective,
              direct = direct,
              mode = 'facing',
              rotate = true,
            }
          )
        then
          service:refused(context, { action = 'rotate', target = target })
        end
      end
    end,
    run = function(pointer: Pointer, input: interaction.Input, edge: interaction.Edge): ()
      if pointer.session then
        return
      end
      local hit = edge.surface
      -- Another observer can still take a refused press: a handle that the lunette modifier is held over drags as it does
      -- without it.
      local function refuse(gesture: Gesture, target: Target?): ()
        edge.claim(function(): ()
          service:refused(context, { action = gesture, target = target })
        end)
      end
      if edge.scroll and pointer.kind == 'mouse' then
        local gesture, target = wheelGesture(pointer, edge), selectedGrab(grabbed(pointer, hit, edge))
        if wheelStep(pointer, input, target, gesture) then
          edge.consume()
          return
        elseif gesture then
          refuse(gesture, target)
          return
        end
      end
      local additive = primaryGesture(pointer, edge)
      if additive ~= nil then
        local target = grabbed(pointer, hit, edge)
        if not target or hit.grabbable == false then
          refuse('move', target)
        else
          trackPress {
            pointer = pointer,
            input = input,
            track = edge.trackPrimary,
            additive = additive,
            surface = hit,
            target = target,
            distance = edge.distance,
          }
        end
        return
      end
      local holding: Holding? = nil
      local rotate = secondaryGesture(pointer, edge)
      if edge.grip and pointer.kind == 'controller' and hit.grabbable ~= false and applies('grab', pointer) then
        holding = 'grip' :: Holding
      elseif rotate then
        holding = 'secondary' :: Holding
      elseif edge.primary and edge.x ~= nil and edge.y ~= nil then
        local triggerGrabs = hit.triggerGrabs
        if triggerGrabs and applies('titlebar-grab', pointer) then
          local answer = triggerGrabs(hit, edge.x, edge.y)
          if pointer.dead or pointer.session or hit.dead then
            return
          end
          assert(type(answer) == 'boolean', 'grab: surface triggerGrabs answers a boolean')
          if answer then
            holding = 'primary' :: Holding
          end
        end
      end
      if not holding then
        return
      end
      local action: Gesture = if rotate then 'rotate' else 'move'
      local target = selectedGrab(grabbed(pointer, hit, edge))
      local effective, direct = poseOf(input, 'beyond'), poseOf(input, 'within')
      if
        not effective
        or not direct
        or not target
        or hit.transformLocked == true
        or not take {
          target = target,
          pointer = pointer,
          holding = holding,
          effective = effective,
          direct = direct,
          distance = edge.distance,
          mode = 'facing',
          rotate = rotate,
        }
      then
        refuse(action, target)
      end
    end,
  })

  context:child(face.definition { service = service, owner = context, head = head, up = UP })
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/grab',
  requires = { interaction.capability, frameContract.capability },
  schema = config.schema,
  init = init,
}
