-- Moves a target with a pointing interactor through a manipulation session. A grip on a grabbable surface, or the
-- primary control on a surface that answers `triggerGrabs`, starts the session, the target follows the hand rigidly, and
-- the release commits it. A second interactor of the same kind on the same target scales it.
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local interaction = require '@lunette-contracts/interaction'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local registrations = require '@lunette-plugins/input/binding-registrations'
local follow = require '@self/private/follow'

type Pointer = interaction.Pointer
type Session = interaction.Session
type Control = interaction.SessionControl
type Surface = interaction.Surface
type Target = interaction.Target

-- How one interactor holds the target: the input it holds with, its last position, and either the hold that the
-- target follows or the scale that it applies against its partner.
type Holding = 'grip' | 'trigger'
type Hand = {
  holding: Holding,
  position: vector,
  hold: follow.Hold?,
  scale: follow.Scale?,
  partner: Pointer?,
}

-- A grab's control, which only this plugin holds, and how each of its hands holds the target.
type Grab = { control: Control, hands: { [Pointer]: Hand } }

export type Config = {}
export type Settings = {}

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

local PANEL: { bindings.SurfaceClass } = { 'content', 'titlebar', 'frame-edge', 'handle' }

-- The bindings the grab acts on, by the input method of each interactor kind.
local SPECS: { bindings.Spec } = {
  {
    name = 'grab',
    description = 'Grabs a grabbable surface and carries it with the interactor.',
    context = 'always',
    controllers = {
      label = 'Grip on a grabbable surface',
      inputs = { { kind = 'controller', controls = { 'grip' }, gestures = { 'hold' }, surfaces = PANEL } },
    },
  },
  {
    name = 'titlebar-grab',
    description = 'Grabs a panel by its titlebar and carries it with the interactor.',
    context = 'always',
    keyboardMouse = {
      label = 'Primary drag on a titlebar outside its buttons',
      inputs = { { kind = 'mouse', controls = { 'primary' }, gestures = { 'drag' }, surfaces = { 'titlebar' } } },
    },
    controllers = {
      label = 'Trigger on a titlebar outside its buttons',
      inputs = { { kind = 'controller', controls = { 'trigger' }, gestures = { 'drag' }, surfaces = { 'titlebar' } } },
    },
  },
  {
    name = 'depth-axis',
    description = 'Moves the held panel nearer or farther along the ray, faster when it is farther away.',
    context = 'grab',
    keyboardMouse = { label = 'Wheel', inputs = { { kind = 'mouse', controls = { 'wheel' } } } },
    controllers = {
      label = 'Thumbstick up and down',
      inputs = { { kind = 'controller', controls = { 'thumbstick-up', 'thumbstick-down' }, gestures = { 'hold' } } },
    },
  },
  {
    name = 'two-handed-scale',
    description = 'Scales the held panel by the change in distance between two interactors.',
    context = 'grab',
    controllers = {
      label = 'Grip the same panel with the other controller',
      inputs = { { kind = 'controller', controls = { 'grip' }, gestures = { 'hold' }, surfaces = PANEL } },
    },
  },
}

local METHODS: { [interaction.InteractorKind]: bindings.Method } = {
  controller = 'controllers',
  hand = 'hands',
  mouse = 'keyboardMouse',
}

local function init(context: plugin.Context, _settings: Settings): ()
  local service: interaction.Service = context:require(interaction.capability)
  local bound = registrations.connect(context, 'desktop/grab/bindings', SPECS)
  local function applies(binding: string, pointer: Pointer): boolean
    return bound:applies(binding, METHODS[pointer.kind] or 'controllers')
  end
  -- Targets are posed in the workspace frame and hands are tracked in runtime space, so the hand is converted. A frame
  -- change cancels every session, so a hold never spans two frames.
  local frame = workspaceFrame.follow(context, 'desktop/grab/workspace-frame')
  local function handPose(input: interaction.Input): Mat4?
    local pose = input.pose
    return if pose then frame:toFrame(pose) else nil
  end
  -- Keyed by the session's read-only view, which `sessionOf` and a pointer's `session` answer.
  local grabs: { [Session]: Grab } = {}

  local function holdFrom(target: Target, hand: Mat4): follow.Hold?
    local pose = target:state().pose
    return if pose then follow.hold(hand, pose) else nil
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

  -- The scale alone is proposed, so the pose does not pass the stages again and is not counted as changed.
  local function scaleWith(grab: Grab, pointer: Pointer, hand: Hand, scale: follow.Scale, pose: Mat4): ()
    local session = grab.control.session
    local partner = hand.partner
    local partnerHand = if partner then grab.hands[partner] else nil
    if not partner or not partnerHand or not attached(session, partner) then
      -- The partner let go, so this hand continues as an ordinary grab from where the target is.
      hand.scale, hand.partner = nil, nil
      hand.hold = holdFrom(session.target, pose)
      return
    end
    local width = follow.scale(scale, follow.separation(hand.position, partnerHand.position), pointer.tuning)
    if width then
      grab.control:propose { scale = width }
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
    local held = if hand.holding == 'trigger' then input.buttons.left == true else input.grip
    if not held or (surface ~= nil and not offered(surfaces, surface)) then
      release(grab, pointer)
      return
    end
    local pose = handPose(input)
    if not pose then
      return
    end
    hand.position = vector.pack(pose:getPosition())
    local scale = hand.scale
    if scale then
      scaleWith(grab, pointer, hand, scale, pose)
      return
    end
    local hold = hand.hold
    if not hold then
      return
    end
    local moved: Mat4?
    local push = if applies('depth-axis', pointer) then input.scrollY or 0 else 0
    hold = follow.push(hold, push, input.dt or 0, pointer.tuning)
    hold, moved = follow.drag(hold, pose, pointer.tuning)
    hand.hold = hold
    if moved then
      control:propose { pose = moved }
    end
  end

  -- A second interactor scales the target against the first; without a separation or a width to scale, it holds the
  -- target as the first does.
  local function join(grab: Grab, pointer: Pointer, holding: Holding, pose: Mat4): ()
    if not grab.control:attach(pointer) then
      return
    end
    local session = grab.control.session
    local position = vector.pack(pose:getPosition())
    local hand: Hand = { holding = holding, position = position }
    local partner = session.interactors[1]
    local partnerHand = if partner and partner ~= pointer then grab.hands[partner] else nil
    local width = session.target:state().scale
    local separation = follow.separation(position, partnerHand and partnerHand.position)
    if partnerHand and width and separation and separation > 0 then
      hand.scale = { separation = separation, width = width }
      hand.partner = partner
    else
      hand.hold = holdFrom(session.target, pose)
    end
    grab.hands[pointer] = hand
  end

  local function start(target: Target, pointer: Pointer, holding: Holding, pose: Mat4): ()
    local begun = service:begin(context, {
      target = target,
      interactor = pointer,
      onInput = onInput,
      onDetached = function(ended: Control, lost: Pointer): ()
        local current = grabs[ended.session]
        if current then
          current.hands[lost] = nil
        end
      end,
      onEnded = function(ended: Control, _ending: interaction.Ending): ()
        grabs[ended.session] = nil
        bound:hold('grab', next(grabs) ~= nil)
      end,
    })
    if not begun then
      return
    end
    local startPose = begun.session.start.pose
    bound:hold('grab', true)
    grabs[begun.session] = {
      control = begun,
      hands = {
        [pointer] = {
          holding = holding,
          position = vector.pack(pose:getPosition()),
          hold = if startPose then follow.hold(pose, startPose) else nil,
        },
      },
    }
  end

  service:onEdge(context, {
    run = function(pointer: Pointer, input: interaction.Input, edge: interaction.Edge): ()
      if pointer.session then
        return
      end
      local hit = edge.surface
      local gripGrab = edge.grip and hit.grabbable ~= false
      local triggerGrab = false
      local triggerGrabs = hit.triggerGrabs
      if triggerGrabs and edge.primary and edge.x ~= nil and edge.y ~= nil and applies('titlebar-grab', pointer) then
        local answer = triggerGrabs(hit, edge.x, edge.y)
        if pointer.dead or pointer.session or hit.dead then
          return
        end
        assert(type(answer) == 'boolean', 'grab: surface triggerGrabs answers a boolean')
        triggerGrab = answer
      end
      if not gripGrab and not triggerGrab then
        return
      end
      local grabTarget: Surface? = hit
      local redirect = hit.grabTarget
      if redirect then
        grabTarget = redirect(hit)
        if pointer.dead or pointer.session then
          return
        end
      end
      -- A transform lock on the surface under the pointer, or on the surface that the grab would move, refuses it.
      if
        not grabTarget
        or hit.transformLocked == true
        or grabTarget.transformLocked == true
        or not edge.offered(grabTarget)
      then
        return
      end
      local pose = handPose(input)
      local target = if pose then service:targetFor(grabTarget) else nil
      if not pose or not target then
        return
      end
      local holding: Holding = if gripGrab then 'grip' else 'trigger'
      local existing = service:sessionOf(target)
      if existing then
        local grab = grabs[existing]
        if grab and applies('two-handed-scale', pointer) then
          join(grab, pointer, holding, pose)
        end
        return
      end
      if holding == 'grip' and not applies('grab', pointer) then
        return
      end
      start(target, pointer, holding, pose)
    end,
  })
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/grab',
  requires = { interaction.capability },
  init = init,
}
