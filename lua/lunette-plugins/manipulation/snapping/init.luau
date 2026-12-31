-- Registers alignment snapping and increment snapping as assist stages with the interaction service, and draws a guide
-- for each active alignment. Increment snapping applies while its modifier is held and replaces alignment snapping. The
-- precision modifier suspends alignment snapping, as does the suspension modifier during a mouse drag. A resize drag
-- snaps the edges it moves. See README.md.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local frameContract = require '@lunette-contracts/frame'
local surfaces = require '@lunette-contracts/surfaces'
local theme = require '@lunette-contracts/theme'
local laser = require '@lunette-contracts/laser'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local registrations = require '@lunette-plugins/input/binding-registrations'
local passState = require '@lunette-plugins/graphics/pass-state'
local facing = require '@lunette-plugins/manipulation/facing'
local alignment = require '@lunette-plugins/manipulation/alignment'
local config = require '@self/config'
local specs = require '@self/private/specs'
local increment = require '@self/private/increment'

type Session = interaction.Session
type Surface = interaction.Surface
type TargetState = interaction.TargetState

export type Config = config.Config
export type Settings = config.Settings

local CONTROL: { KeyCode } = { 'lctrl', 'rctrl' }
local ALT: { KeyCode } = { 'lalt', 'ralt' }
-- The mouse pointer's precision modifier, which slows the cursor during a mouse drag.
local SHIFT: { KeyCode } = { 'lshift', 'rshift' }

-- The panels that a target aligns with: every other live, visible surface that is posed on its own. A surface that
-- directs its grab elsewhere is attached to another panel and moves with it, so it is not a reference.
local function references(all: { Surface }, own: Surface): { alignment.Panel }
  local panels: { alignment.Panel } = {}
  for _, surface in all do
    local pose, width, height = surface.pose, surface.width, surface.height
    if
      surface ~= own
      and not surface.dead
      and surface.hidden ~= true
      and surface.setPose ~= nil
      and surface.grabTarget == nil
      and pose
      and width
      and height
      and width > 0
      and height > 0
    then
      panels[#panels + 1] = {
        pose = pose,
        width = width,
        height = height,
        curve = surface.curve or 0,
        curveAxis = surface.curveAxis or 0,
      }
    end
  end
  return panels
end

local function init(context: plugin.Context, settings: Settings): ()
  local service: interaction.Service = context:require(interaction.capability)
  local frames: frameContract.Service = context:require(frameContract.capability)
  local offered: surfaces.Service = context:require(surfaces.capability)
  local themes: theme.Service = context:require(theme.capability)
  local lasers = plugin.connectOptional(context, 'desktop/snapping/laser', laser.capability)
  local bound = registrations.connect(
    context,
    'desktop/snapping/bindings',
    specs.list(function(): boolean
      local pointer = service:pointerOf 'mouse'
      local session = if pointer then pointer.session else nil
      return session ~= nil and session.target.supports.pose == true
    end)
  )
  local frame = workspaceFrame.follow(context, 'desktop/snapping/workspace-frame')
  local steps: increment.Steps = {
    distance = settings.increment.distance,
    angle = math.rad(settings.increment.angle),
    scale = settings.increment.scale,
    content = settings.increment.content,
  }
  -- The guides of each session's latest proposal with a pose. A session that ends drops its guides at the next draw.
  local active: { [Session]: { alignment.Guide } } = setmetatable({}, { __mode = 'k' }) :: any
  -- The scene of the other panels for the one session whose proposals snap now. Other panels stay where they are
  -- during a session, so its first proposal builds the scene and its later proposals reuse it. A proposal of another
  -- session replaces it, and a session that ends drops it at the next draw. A scene holds geometry and no surface, and
  -- the table holds its session weakly.
  local scenes: { [Session]: alignment.Scene } = setmetatable({}, { __mode = 'k' }) :: any

  local function down(keys: { KeyCode }): boolean
    for _, key in keys do
      if frames:isKeyDown(key) then
        return true
      end
    end
    return false
  end
  local function upperFace(): boolean
    local connection = lasers()
    return connection ~= nil
      and (connection.service:faceButton('left', 'upper') or connection.service:faceButton('right', 'upper'))
  end
  -- The mouse modifiers apply during a mouse drag, and the controller modifier during a controller grab.
  local function incrementing(session: Session): boolean
    if session.kind == 'mouse' then
      return bound:applies('increment', 'keyboardMouse') and down(CONTROL)
    elseif session.kind == 'controller' then
      return bound:applies('increment', 'controllers') and upperFace()
    end
    return false
  end
  -- A user who slows a manipulation places the target by eye, and a snap would undo the small motion. A hand has no
  -- precision modifier.
  local function suspended(session: Session): boolean
    if session.kind == 'mouse' then
      return down(SHIFT) or (bound:applies('suspend', 'keyboardMouse') and down(ALT))
    elseif session.kind == 'controller' then
      local connection = lasers()
      return connection ~= nil and connection.service:precision() ~= nil
    end
    return false
  end
  -- The reaches of a snap for a target `distance` metres from the head.
  local function tuning(distance: number): alignment.Tuning
    local given = settings.alignment
    return {
      distance = math.tan(math.rad(given.gap)) * distance,
      angle = math.rad(given.turn),
      hold = given.hold,
      near = math.tan(math.rad(given.near)) * distance,
    }
  end
  local function head(): vector?
    local headset = lovr.headset
    if not headset or not headset.isTracked 'head' then
      return nil
    end
    local x, y, z, angle, ax, ay, az = headset.getPose 'head'
    return facing.position(frame:toFrame(lovr.math.newMat4(x, y, z, angle, ax, ay, az)))
  end

  -- The head as each session that the mouse drives first saw it. The mouse alone moves such a target, so the head's
  -- movement does not change what the target snaps to.
  local starts: { [Session]: vector } = setmetatable({}, { __mode = 'k' }) :: any
  local function eyesOf(session: Session): vector?
    if session.kind ~= 'mouse' then
      return head()
    end
    local start = starts[session] or head()
    if start then
      starts[session] = start
    end
    return start
  end

  local function sceneOf(session: Session, own: Surface): alignment.Scene
    local scene = scenes[session]
    if scene == nil then
      table.clear(scenes)
      scene = alignment.scene(references(offered:all(), own))
      scenes[session] = scene
    end
    return scene
  end

  -- The units of content per metre across at the session's start, which a resize keeps.
  local function density(session: Session): number?
    local start = session.start
    local content, width = start.contentSize, start.scale
    return if content and width and width > 0 then content.width / width else nil
  end

  -- A resize drag's proposal with its moved edges snapped to the other panels' edges and centres, or nil when it is
  -- not one. The session keeps the opposite edges in place, so the content size alone changes. A drag that scales the
  -- target moves edges too, and proposes no content size, so it does not align.
  local function alignResize(session: Session, state: TargetState): TargetState?
    local size, edges, start = state.contentSize, session.edges, session.start
    local surface = session.target.surface
    local pose, content, units = start.pose, start.contentSize, density(session)
    if state.pose or not size or not edges or not surface or not pose or not content or not units then
      return nil
    end
    local eyes = eyesOf(session)
    local distance = if eyes then vector.magnitude(facing.position(pose) - eyes) else 1
    local resized = alignment.resize({
      pose = pose,
      width = content.width / units,
      height = content.height / units,
      curve = surface.curve or 0,
      curveAxis = surface.curveAxis or 0,
    }, size.width / units, size.height / units, sceneOf(session, surface), edges, tuning(distance))
    active[session] = if #resized.guides > 0 then resized.guides else nil
    return {
      pose = nil,
      scale = state.scale,
      contentSize = { width = resized.width * units, height = resized.height * units },
      curvature = state.curvature,
    }
  end

  -- The proposal snapped to the other panels and the workspace frame, or nil when alignment does not apply to it.
  local function align(session: Session, state: TargetState): TargetState?
    local pose = state.pose
    local surface = session.target.surface
    local width, height = if surface then surface.width else nil, if surface then surface.height else nil
    if not pose or not surface or not width or not height or width <= 0 or height <= 0 then
      return nil
    end
    local scale = state.scale or width
    local eyes = eyesOf(session)
    local distance = if eyes then vector.magnitude(facing.position(pose) - eyes) else 1
    local snapped = alignment.snapIn({
      pose = pose,
      width = scale,
      height = height * scale / width,
      -- A scale keeps the bend, so the radius follows the width.
      curve = (surface.curve or 0) * width / scale,
      curveAxis = surface.curveAxis or 0,
    }, sceneOf(session, surface), { head = eyes }, session.subspace, tuning(distance))
    active[session] = if #snapped.guides > 0 then snapped.guides else nil
    return { pose = snapped.pose, scale = state.scale, contentSize = state.contentSize, curvature = state.curvature }
  end

  -- Alignment registers before increment, and each stands aside while the other applies.
  service:addStage(context, {
    kind = 'assist',
    run = function(session: Session, state: TargetState): TargetState
      if not settings.alignment.enabled or incrementing(session) or suspended(session) then
        active[session] = nil
        return state
      end
      -- A proposal without a pose, such as a two-handed grab's scale, keeps the guides of the last pose.
      return alignResize(session, state) or align(session, state) or state
    end,
  })
  service:addStage(context, {
    kind = 'assist',
    run = function(session: Session, state: TargetState): TargetState
      if not incrementing(session) then
        return state
      end
      return increment.apply(session.start, state, session.subspace, steps, session.edges ~= nil)
    end,
  })

  frames:onDraw(context, {
    phase = 'feedback',
    run = function(pass: Pass): ()
      for session in table.clone(active) do
        if not session.live then
          active[session] = nil
        end
      end
      local cached = next(scenes)
      if cached and not cached.live then
        table.clear(scenes)
      end
      if next(active) == nil then
        return
      end
      local color = settings.guideColor or themes:current().colors.accent
      local eyes = head()
      -- The distance from the head, or one metre without a tracked head.
      local function reach(point: vector): number
        return if eyes == nil then 1 else vector.magnitude(point - eyes)
      end
      local thickness = math.rad(settings.guideWidth)
      passState.withRestore(pass, function(): ()
        pass:setShader()
        pass:setMaterial(nil)
        pass:setColor(color[1], color[2], color[3], color[4])
        pass:setDepthTest()
        pass:setDepthWrite(false)
        pass:transform(frame:shared())
        for _, guides in active do
          for _, guide in guides do
            pass:capsule(guide.from, guide.to, thickness * reach((guide.from + guide.to) / 2) / 2)
          end
        end
      end)
    end,
  })
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/snapping',
  requires = { interaction.capability, frameContract.capability, surfaces.capability, theme.capability },
  schema = config.schema,
  init = init,
}
