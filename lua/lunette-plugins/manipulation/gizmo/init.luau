-- Draws a gizmo on each selected target and offers its handles for pointing: three translation arrows, three plane
-- handles, three rotation rings, a uniform scale handle, and a done handle that clears the selection. A press of the
-- primary control on a handle, or a fingertip that touches one, starts a session constrained to that handle's degree
-- of freedom, which the drag drives and the release commits, so snapping, cancellation, and undo apply. The hide and
-- frame-axes toggles are saved settings, which the plugin contributes to the Transform section's outlet. A handle drag
-- is a press of a visible control, so the plugin registers no bindings. See README.md.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local selectionContract = require '@lunette-contracts/selection'
local frameContract = require '@lunette-contracts/frame'
local surfaces = require '@lunette-contracts/surfaces'
local theme = require '@lunette-contracts/theme'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local passState = require '@lunette-plugins/graphics/pass-state'
local geometry = require '@lunette-plugins/manipulation/gizmo-geometry'
local ui = require '@lunette-plugins/ui/react'
local config = require '@self/config'
local drawing = require '@self/private/drawing'
local touch = require '@self/private/touch'
local toggles = require '@self/private/toggles'

type Pointer = interaction.Pointer
type Surface = interaction.Surface
type Target = interaction.Target
type Control = interaction.SessionControl

export type Config = config.Config
export type Settings = config.Settings

-- The surface that offers a gizmo's handles for pointing. A hit's x is the handle's index in the geometry's handle
-- list. It directs its grab to its target's surface, so a binding that acts on the panel under the cursor, such as the
-- adjust binding, acts on that panel over a handle. Its fields are its own, so retiring it marks it dead.
type GizmoSurface = {
  kind: nil,
  dead: boolean,
  grabbable: boolean,
  grabTarget: (Surface) -> Surface?,
  frameAt: (Surface, number, number) -> boolean,
  raycast: (Surface, vector, vector, boolean?) -> (number?, number?, number?),
  triggerDrags: (Surface, number, number) -> boolean,
  onPointer: (Surface, interaction.PointerEvent) -> (),
}

-- The gizmo of one selected target: the surface that offers its handles, its placement while it shows, the handle
-- that each pointer hovers, and how a fingertip presses a handle.
type Gizmo = {
  target: Target,
  surface: GizmoSurface,
  placement: geometry.Placement?,
  hovered: { [Pointer]: geometry.Handle? },
  press: (geometry.Handle, vector) -> touch.Drag?,
}

-- A handle drag in progress: its gizmo, the drag that the geometry measures, and its session's control.
type Drag = {
  gizmo: Gizmo,
  drag: geometry.Drag,
  control: Control,
}

-- The least width in metres that a fingertip's scale drag proposes, which is the interaction service's default least
-- width for a pointer's.
local TOUCH_LEAST = 0.15

-- What a target's gizmo stands on, from its state and the surface it moves, or nil for a target without a pose or a
-- width.
local function standing(target: Target): geometry.Target?
  local state = target:state()
  local pose, surface = state.pose, target.surface
  local width = if surface and surface.width then surface.width else state.scale
  if pose == nil or width == nil or width <= 0 then
    return nil
  end
  local height = if surface and surface.height and surface.height > 0 then surface.height else width
  return {
    pose = pose,
    width = width,
    height = height,
    curve = if surface then surface.curve or 0 else 0,
    curveAxis = if surface then surface.curveAxis or 0 else 0,
  }
end

-- The handle's index in the geometry's handle list, which a hit reports as its x.
local function indexOf(which: geometry.Handle): number?
  for index, listed in geometry.HANDLES do
    if listed == which then
      return index
    end
  end
  return nil
end

local function init(context: plugin.Context, settings: Settings): ()
  local service: interaction.Service = context:require(interaction.capability)
  local selection: selectionContract.Service = context:require(selectionContract.capability)
  local frames: frameContract.Service = context:require(frameContract.capability)
  local offered: surfaces.Service = context:require(surfaces.capability)
  local themes: theme.Service = context:require(theme.capability)
  local follower = workspaceFrame.follow(context, 'desktop/gizmo/workspace-frame')

  local choices = ui.store<<toggles.Choices>>(table.freeze { hidden = settings.hidden, frameAxes = settings.frameAxes })
  local byTarget: { [Target]: Gizmo } = {}
  local bySurface: { [Surface]: Gizmo } = {}
  local listed: { Surface } = {}
  local drags: { [interaction.Session]: Drag } = {}

  local function head(): vector?
    local headset = lovr.headset
    if not headset or not headset.isTracked 'head' then
      return nil
    end
    local x, y, z = headset.getPose 'head'
    return follower:pointToFrame(vector.create(x, y, z))
  end

  -- A runtime-space ray in the workspace frame, with a unit direction.
  local function toFrame(origin: vector, direction: vector): (vector, vector)
    return follower:pointToFrame(origin), vector.normalize(follower:directionToFrame(direction))
  end

  local function onInput(
    control: Control,
    pointer: Pointer,
    input: interaction.Input,
    _: { read [number]: Surface }
  ): ()
    local entry = drags[control.session]
    if entry == nil then
      return
    end
    if input.buttons.left ~= true then
      control:commit()
      return
    end
    local origin, direction = toFrame(input.origin, input.direction)
    control:propose(geometry.follow(entry.drag, origin, direction, pointer.tuning.resizeMinimum))
  end

  -- Presses a handle: the done handle clears the selection, and another handle starts the drag that `start` makes from
  -- the placement and the target's state, whose session the pointer, or else the caller, drives.
  local function press(
    gizmo: Gizmo,
    which: geometry.Handle,
    pointer: Pointer?,
    start: (geometry.Placement, interaction.TargetState) -> geometry.Drag?
  ): Drag?
    local placement = gizmo.placement
    if which.kind == 'done' then
      selection:clear()
      return nil
    elseif placement == nil then
      return nil
    end
    local drag = start(placement, gizmo.target:state())
    if drag == nil then
      return nil
    end
    local control = service:begin(context, {
      target = gizmo.target,
      interactor = pointer,
      constraints = { geometry.constraint(drag) },
      onInput = if pointer then onInput else nil,
      onEnded = function(ended: Control, _ending: interaction.Ending): ()
        drags[ended.session] = nil
      end,
    })
    if control == nil then
      return nil
    end
    local entry: Drag = { gizmo = gizmo, drag = drag, control = control }
    drags[control.session] = entry
    return entry
  end

  local function newGizmo(target: Target): Gizmo
    local gizmo: Gizmo
    local surface: GizmoSurface = {
      kind = nil,
      dead = false,
      grabbable = false,
      grabTarget = function(_self: Surface): Surface?
        return target.surface
      end,
      frameAt = function(_self: Surface, _x: number, _y: number): boolean
        return true
      end,
      -- A hidden gizmo takes no hit. Elsewhere the ray reaches the content behind it.
      raycast = function(
        _self: Surface,
        origin: vector,
        direction: vector,
        _backFace: boolean?
      ): (number?, number?, number?)
        local placement = gizmo.placement
        if gizmo.surface.dead or placement == nil then
          return nil, nil, nil
        end
        local which, distance = geometry.hit(placement, toFrame(origin, direction))
        if which == nil then
          return nil, nil, nil
        end
        return indexOf(which), 0, distance
      end,
      -- A press on a handle drags it, so the laser keeps its ray live rather than holding it still for a click.
      triggerDrags = function(_self: Surface, _x: number, _y: number): boolean
        return true
      end,
      onPointer = function(_self: Surface, event: interaction.PointerEvent): ()
        local which = if event.x then geometry.HANDLES[event.x] else nil
        if (event.kind == 'enter' or event.kind == 'move') and which then
          gizmo.hovered[event.pointer] = which
        elseif event.kind == 'leave' then
          gizmo.hovered[event.pointer] = nil
        end
      end,
    }
    gizmo = {
      target = target,
      surface = surface,
      placement = nil :: geometry.Placement?,
      hovered = {},
      press = function(which: geometry.Handle, point: vector): touch.Drag?
        return press(
          gizmo,
          which,
          nil,
          function(placement: geometry.Placement, state: interaction.TargetState): geometry.Drag?
            return geometry.begin(placement, which, state, point)
          end
        )
      end,
    }
    return gizmo
  end

  local function retire(gizmo: Gizmo): ()
    byTarget[gizmo.target] = nil
    bySurface[gizmo.surface] = nil
    gizmo.surface.dead = true
    gizmo.placement = nil
  end

  -- Whether a target shows its gizmo: the gizmo is not hidden, and the target lives, shows, and can be moved.
  local function shows(target: Target): boolean
    return not choices:get().hidden and not target.dead and not target.hidden and not target.transformLocked
  end

  -- Places a gizmo on each selected target that shows one, and retires the gizmos of targets that left the selection.
  local function refresh(): ()
    local eyes = head()
    local frameAxes = choices:get().frameAxes
    local angle = math.rad(settings.size)
    local seen: { [Target]: boolean } = {}
    table.clear(listed)
    for _, target in selection:targets() do
      seen[target] = true
      local gizmo = byTarget[target]
      if gizmo == nil then
        gizmo = newGizmo(target)
        byTarget[target] = gizmo
        bySurface[gizmo.surface] = gizmo
      end
      local stands = if shows(target) then standing(target) else nil
      gizmo.placement = if stands
        then geometry.place(stands, { head = eyes, angle = angle, frameAxes = frameAxes })
        else nil
      for pointer, _ in table.clone(gizmo.hovered) do
        if pointer.dead or pointer.hovered ~= gizmo.surface then
          gizmo.hovered[pointer] = nil
        end
      end
      if gizmo.placement then
        listed[#listed + 1] = gizmo.surface
      end
    end
    for target, gizmo in table.clone(byTarget) do
      if not seen[target] then
        retire(gizmo)
      end
    end
  end

  offered:offer(context, {
    name = 'desktop/gizmo',
    list = function(): { Surface }
      return table.clone(listed)
    end,
  })

  service:onEdge(context, {
    run = function(pointer: Pointer, input: interaction.Input, edge: interaction.Edge): ()
      local gizmo = bySurface[edge.surface]
      local placement = if gizmo then gizmo.placement else nil
      if gizmo == nil or placement == nil or pointer.session or not edge.primary then
        return
      end
      local origin, direction = toFrame(input.origin, input.direction)
      local which = geometry.hit(placement, origin, direction)
      if which == nil then
        return
      end
      edge.consume()
      press(gizmo, which, pointer, function(placed: geometry.Placement, state: interaction.TargetState): geometry.Drag?
        return geometry.aim(placed, which, state, origin, direction)
      end)
    end,
  })

  local touches = touch.new {
    fingertip = function(hand: touch.Hand): vector?
      local tip = touch.fingertip(hand)
      return if tip then follower:pointToFrame(tip) else nil
    end,
    near = function(hand: touch.Hand, near: boolean): ()
      service:reportNear(context, hand, near)
    end,
    least = TOUCH_LEAST,
  }

  frames:onUpdate(context, {
    phase = 'scene',
    -- After the owners and placement memory have posed and sized their panels this frame.
    order = 100,
    run = function(dt: number): ()
      refresh()
      if settings.touch then
        local shown: { touch.Touchable } = {}
        for _, gizmo in byTarget do
          shown[#shown + 1] = gizmo
        end
        touches:update(dt, shown)
      end
    end,
  })

  -- The handles to draw lighter on a gizmo: those its pointers hover and those its drags hold.
  local function lit(gizmo: Gizmo): { [geometry.Handle]: boolean }
    local handles: { [geometry.Handle]: boolean } = {}
    for _, which in gizmo.hovered do
      if which then
        handles[which] = true
      end
    end
    for session, entry in drags do
      if entry.gizmo == gizmo and session.live then
        handles[entry.drag.handle] = true
      end
    end
    return handles
  end

  frames:onDraw(context, {
    phase = 'scene',
    -- After the panels, which the rings depth-test against without writing depth.
    order = 100,
    run = function(pass: Pass): ()
      if #listed == 0 then
        return
      end
      local colors = themes:current().colors
      passState.withRestore(pass, function(): ()
        pass:setShader()
        pass:setMaterial(nil)
        pass:transform(follower:current())
        for _, gizmo in byTarget do
          local placement = gizmo.placement
          if placement and not gizmo.surface.dead then
            drawing.draw(pass, placement, lit(gizmo), colors)
          end
        end
      end)
    end,
  })

  context:child(toggles.definition(choices, function(choice: toggles.Choice, value: boolean): ()
    local current = choices:get()
    if (if choice == 'hidden' then current.hidden else current.frameAxes) == value then
      return
    end
    choices:set(table.freeze {
      hidden = if choice == 'hidden' then value else current.hidden,
      frameAxes = if choice == 'frameAxes' then value else current.frameAxes,
    })
    context:save { [choice] = value }
  end))

  context:effect(function(): () -> ()
    return function(): ()
      for _, gizmo in table.clone(byTarget) do
        retire(gizmo)
      end
    end
  end)
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/gizmo',
  requires = {
    interaction.capability,
    selectionContract.capability,
    frameContract.capability,
    surfaces.capability,
    theme.capability,
  },
  schema = config.schema,
  init = init,
}
