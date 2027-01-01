-- Keyboard manipulation in the manner of Blender's modal transforms. The transform move, rotate, and scale chords start
-- a session on the selection, on the panel under the cursor, or on the arrangement over empty space. The session holds
-- key routing and attaches the mouse so its motion drives the session and the cursor's precision modifier and
-- increment snapping apply. Inside the session, the axis and plane keys constrain it, typed text sets an exact value,
-- and Enter or the primary button commits it while the secondary button cancels it, as Escape cancels every session that
-- holds key routing. A readout below the target shows the session's state. The nudge chords move the selection by one
-- increment through a coalescing session. See README.md.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local selectionContract = require '@lunette-contracts/selection'
local frameContract = require '@lunette-contracts/frame'
local theme = require '@lunette-contracts/theme'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local passState = require '@lunette-plugins/graphics/pass-state'
local shared = require '@lunette-plugins/graphics/readout'
local registrations = require '@lunette-plugins/input/binding-registrations'
local facing = require '@lunette-plugins/manipulation/facing'
local config = require '@self/config'
local specs = require '@self/private/specs'
local modal = require '@self/private/modal'
local motion = require '@self/private/motion'
local readout = require '@self/private/readout'
local refusal = require '@self/private/refusal'

type Pointer = interaction.Pointer
type Surface = interaction.Surface
type Target = interaction.Target
type Control = interaction.SessionControl

export type Config = config.Config
export type Settings = config.Settings

-- The live keyboard manipulation: its control, its modal state, the view from the head through the target at the
-- start, and the geometry that its operation and constraint give. `first` is the cursor's ray at the first mouse
-- update, which a constraint's track measures the mouse's travel from, and `ray` the latest one. `drag` is the drag
-- along the current track, begun at the first update after the constraint changed. `buttons` holds the mouse buttons
-- that the last update held, so a press is seen once. `amount` is the amount of the latest proposal, which the readout
-- shows. `repeating` is whether the latest key press was a repeat, which the text it types follows.
type Modal = {
  control: Control,
  state: modal.State,
  view: facing.View,
  geometry: motion.Geometry,
  first: motion.Ray?,
  ray: motion.Ray?,
  drag: motion.Drag?,
  buttons: { left: boolean, right: boolean }?,
  least: number,
  amount: number,
  repeating: boolean,
}

-- A coalescing nudge session, the offset its nudges have moved its target from the start, and the key of the latest
-- nudge while it stays held, which holds the session open.
type Nudge = {
  control: Control,
  offset: vector,
  key: KeyCode?,
}

-- The workspace frame's up, which the readout's facing keeps.
local UP = vector.pack(0, 1, 0)

-- The least width in metres that a session without the mouse scales its target to, the interaction service's default
-- for a pointer.
local LEAST = 0.15

-- The order in the binding phase at which the keys after a refused manipulation are withheld: before the bindings broker,
-- which takes the default order.
local REFUSED_ORDER = -50

-- The keys whose repeats act again. A held axis, commit, or cancel key acts once, and the text of a held key types as
-- `onText` states.
local REPEATS: { [KeyCode]: boolean } = { backspace = true }

-- Each nudge's direction in the target's own axes. A target's front, its +Z axis, faces the viewer.
local NUDGES: { [specs.Nudge]: vector } = {
  left = vector.pack(-1, 0, 0),
  right = vector.pack(1, 0, 0),
  up = vector.pack(0, 1, 0),
  down = vector.pack(0, -1, 0),
  nearer = vector.pack(0, 0, 1),
  farther = vector.pack(0, 0, -1),
}

-- Whether an event's modifiers are the plane modifier, and whether they include another that the event's binding does
-- not name. The lunette modifier still held from the chord that started the session, and the lock modifiers and AltGr,
-- take no part.
local function modifiersOf(modifiers: { read [number]: string }, lunetteModifier: string): (boolean, boolean)
  local shift, other = false, false
  for _, name in modifiers do
    if name == 'shift' then
      shift = true
    elseif name ~= lunetteModifier and (name == 'control' or name == 'alt' or name == 'logo') then
      other = true
    end
  end
  return shift, other
end

local function init(context: plugin.Context, settings: Settings): ()
  local service: interaction.Service = context:require(interaction.capability)
  local selection: selectionContract.Service = context:require(selectionContract.capability)
  local frames: frameContract.Service = context:require(frameContract.capability)
  local themes: theme.Service = context:require(theme.capability)
  local follower = workspaceFrame.follow(context, 'desktop/chords/workspace-frame')
  local bound: registrations.Set
  local current: Modal? = nil
  local nudges: { [interaction.Session]: Nudge } = {}
  local refused = refusal.new()

  local function applies(name: string): boolean
    return bound:applies(name, 'keyboardMouse')
  end

  local function head(): vector?
    local headset = lovr.headset
    if not headset or not headset.isTracked 'head' then
      return nil
    end
    local x, y, z = headset.getPose 'head'
    return follower:pointToFrame(vector.create(x, y, z))
  end

  -- When a group pivots about the head, its centre still gives the mouse a track away from the ray origin.
  local function chosen(mode: modal.Mode, eyes: vector?): (Target?, vector?)
    local target = selection:toolTarget()
    if target then
      return target, nil
    end
    local under = service:under 'mouse'
    if under then
      return selection:forSurface(under.panel), nil
    end
    local members = selection:allTargets()
    local pivot = if mode ~= 'move' then eyes else nil
    if not pivot then
      return if #members == 1 then members[1] else service:groupTarget(members), nil
    end
    local centre = vector.zero
    for _, member in members do
      local pose = member:state().pose
      if pose then
        centre += facing.position(pose)
      end
    end
    return service:groupTarget(members, pivot), if #members > 0 then centre / #members else nil
  end

  local function propose(
    entry: Modal,
    proposal: interaction.TargetState,
    kind: interaction.ProposalKind,
    amount: number
  )
    entry.amount = amount
    entry.control:propose(proposal, kind)
  end

  -- Proposes what the manipulation's input sets now: the typed value, or the mouse's travel along the track, or, with
  -- neither, the start.
  local function drive(entry: Modal): ()
    local value = modal.value(entry.state)
    if value then
      local proposal, amount = motion.typed(entry.geometry, value, entry.least)
      propose(entry, proposal, 'exact', amount)
      return
    end
    local first, ray = entry.first, entry.ray
    if not first or not ray then
      local proposal, amount = motion.unchanged(entry.geometry)
      propose(entry, proposal, 'exact', amount)
      return
    end
    -- A constraint's track measures the travel from the cursor's ray at the start, as Blender does, so pressing an
    -- axis key keeps the part of the travel along that axis.
    local drag = entry.drag or motion.begin(entry.geometry, motion.onTrack(entry.geometry, first))
    entry.drag = drag
    local proposal, amount = motion.propose(entry.geometry, drag, motion.onTrack(entry.geometry, ray), entry.least)
    propose(entry, proposal, 'motion', amount)
  end

  local function reconstrain(entry: Modal): ()
    local geometry = motion.geometry(entry.state.mode, entry.state.constraint, entry.control.session.start, entry.view)
    if geometry == nil then
      return
    end
    entry.geometry, entry.drag = geometry, nil
    entry.control:setConstraints { geometry.constraint }
    drive(entry)
  end

  local function onKey(control: Control, event: frameContract.HostKeyEvent): ()
    local entry = current
    if entry == nil or entry.control ~= control or not context:active() then
      return
    end
    local key = event.key
    entry.repeating = event.isRepeat
    if event.isRepeat and not REPEATS[key] then
      return
    end
    local shift, other = modifiersOf(event.modifiers, bound:modifier())
    if other then
      return
    end
    local state = entry.state
    local axis = modal.axisOf(key)
    if axis then
      if applies(if shift then 'plane' else 'axis') and modal.constrain(state, axis, shift) then
        reconstrain(entry)
      end
    elseif shift then
      return
    elseif key == 'backspace' then
      if applies 'erase' and modal.erase(state) then
        drive(entry)
      end
    elseif key == 'return' or key == 'kpenter' then
      if applies 'commit' then
        control:commit()
      end
    elseif key == 'tab' then
      if applies 'cycle-axis' and modal.cycle(state) then
        reconstrain(entry)
      end
    end
  end

  -- Types a value from the text that the keys type, so the user's layout decides the characters. The text of a held
  -- key's repeat types again, except a minus or a period, so a held minus does not switch the sign back and forth.
  local function onText(control: Control, event: frameContract.HostTextEvent): ()
    local entry = current
    if entry == nil or entry.control ~= control or not context:active() then
      return
    end
    local _, other = modifiersOf(event.modifiers, bound:modifier())
    if other or not applies 'value' then
      return
    end
    local changed = false
    for _, code in utf8.codes(event.text) do
      local character = modal.character(utf8.char(code))
      if character and not (entry.repeating and (character == '-' or character == '.')) then
        changed = modal.type(entry.state, character) or changed
      end
    end
    if changed then
      drive(entry)
    end
  end

  local function onInput(
    control: Control,
    pointer: Pointer,
    input: interaction.Input,
    _: { read [number]: Surface }
  ): ()
    local entry = current
    if entry == nil or entry.control ~= control then
      return
    end
    local left, right = input.buttons.left == true, input.buttons.right == true
    local seen = entry.buttons
    entry.buttons = { left = left, right = right }
    -- A button already held at the first update was pressed before the session, so only a later press acts.
    if seen and left and not seen.left and applies 'commit' then
      control:commit()
      return
    elseif seen and right and not seen.right and applies 'cancel' then
      control:cancel 'user'
      return
    end
    entry.least = pointer.tuning.resizeMinimum
    local ray: motion.Ray = {
      origin = follower:pointToFrame(input.origin),
      direction = vector.normalize(follower:directionToFrame(input.direction)),
    }
    entry.first = entry.first or ray
    entry.ray = ray
    if not modal.typing(entry.state) then
      drive(entry)
    end
  end

  local function begin(target: Target, pointer: Pointer?): Control?
    return service:begin(context, {
      target = target,
      interactor = pointer,
      keyRouting = true,
      onInput = onInput,
      onKey = onKey,
      onText = onText,
      onEnded = function(ended: Control, _ending: interaction.Ending): ()
        local entry = current
        if entry and entry.control == ended then
          current = nil
          bound:hold('keyboard-manipulation', {})
        end
      end,
    })
  end

  -- Answers whether the manipulation started.
  local function start(mode: modal.Mode, target: Target?, eyes: vector?, centre: vector?): boolean
    local component: interaction.Component = if mode == 'scale' then 'scale' else 'pose'
    if target == nil or target.supports[component] ~= true then
      return false
    end
    local state = modal.new(mode)
    local pose = target:state().pose
    if pose == nil then
      return false
    end
    -- Without a tracked head, or with the head at the target, the target's front stands for the direction to the head.
    local track = centre or facing.position(pose)
    local view = if eyes then facing.view(track, eyes) else nil
    if view == nil then
      local x, y, z = facing.orientation(pose):mul(0, 0, 1, 0)
      if centre and eyes then
        -- The arrangement can surround the head, so its centre need not provide a viewing direction.
        local aim = service:aimOf 'mouse'
        local forward = if aim then follower:directionToFrame(aim.direction) else vector.pack(-x, -y, -z)
        track = eyes + vector.normalize(forward)
        view = facing.view(track, eyes)
      else
        view = facing.view(track, track + vector.pack(x, y, z))
      end
    end
    if view == nil then
      return false
    end
    local mouse = service:pointerOf 'mouse'
    if mouse and mouse.session then
      mouse = nil
    end
    -- A mouse that cannot join, such as one withdrawn this frame, leaves the session to the keyboard.
    local control = begin(target, mouse) or (if mouse then begin(target, nil) else nil)
    if control == nil then
      return false
    end
    local geometry = motion.geometry(mode, state.constraint, control.session.start, view)
    if geometry == nil then
      control:cancel 'user'
      return false
    end
    control:setConstraints { geometry.constraint }
    current = {
      control = control,
      state = state,
      view = view,
      geometry = geometry,
      least = if mouse then mouse.tuning.resizeMinimum else LEAST,
      amount = 0,
      repeating = false,
    }
    bound:hold('keyboard-manipulation', { 'keyboardMouse' })
    return true
  end

  -- A user types a manipulation's keys without waiting to see it start, so those that follow a refused one are withheld
  -- from the content too.
  local function run(mode: modal.Mode): ()
    if not context:active() then
      return
    end
    local aim = service:aimOf 'mouse'
    local eyes = head() or (if aim then follower:pointToFrame(aim.origin) else nil)
    local target, centre = chosen(mode, eyes)
    if start(mode, target, eyes, centre) then
      refusal.clear(refused)
    else
      refusal.begin(refused)
      service:refused(context, { action = mode, target = target })
    end
  end
  frames:onKey(context, {
    phase = 'binding',
    order = REFUSED_ORDER,
    run = function(event: frameContract.HostKeyEvent): boolean?
      return refusal.key(refused, event)
    end,
  })
  frames:onMouse(context, {
    phase = 'binding',
    order = REFUSED_ORDER,
    run = function(event: frameContract.HostMouseEvent): boolean?
      return refusal.mouse(refused, event)
    end,
  })
  frames:onUpdate(context, {
    phase = 'input',
    run = function(dt: number): ()
      refusal.tick(refused, dt)
    end,
  })

  -- After a member closes or hides, sessionOf prunes it before the burst is matched to the selection.
  local function matches(held: Target, target: Target): boolean
    if held == target then
      return true
    end
    local members = held.members
    local selected = target.members or { target }
    if members == nil or #members ~= #selected then
      return false
    end
    for _, member in selected do
      if table.find(members, member) == nil then
        return false
      end
    end
    return true
  end

  local function beginNudge(target: Target): Nudge?
    local control = service:begin(context, {
      target = target,
      coalesce = true,
      onEnded = function(ended: Control, _ending: interaction.Ending): ()
        nudges[ended.session] = nil
      end,
    })
    if control == nil then
      service:refused(context, { action = 'move', target = target })
      return nil
    end
    local entry: Nudge = { control = control, offset = vector.zero, key = nil }
    nudges[control.session] = entry
    return entry
  end

  -- Moves the tool target by one increment in its starting axes. A burst extends the coalescing session, which stays
  -- open until the held key is released even when the first repeat comes after the coalescing interval.
  local function nudge(direction: specs.Nudge, key: KeyCode): ()
    if not context:active() then
      return
    end
    local target = selection:toolTarget()
    if target == nil then
      return
    end
    local live = service:sessionOf(target)
    local held = if live and live.live and matches(live.target, target) then nudges[live] else nil
    local entry = held or beginNudge(target)
    if entry == nil then
      return
    end
    local start = entry.control.session.start.pose
    if start then
      local orientation = facing.orientation(start)
      local unit = NUDGES[direction]
      local x, y, z = orientation:mul(unit.x, unit.y, unit.z, 0)
      entry.offset += vector.pack(x, y, z) * settings.nudge
      entry.control:propose({
        pose = facing.place(facing.position(start) + entry.offset, orientation, facing.scale(start)),
      }, 'exact')
      entry.key = key
      entry.control:holdOpen(true)
    end
  end

  -- Lets a nudge session go once the key of its latest nudge is released.
  frames:onKeyRelease(context, {
    run = function(event: frameContract.HostKeyRelease): ()
      for _, entry in nudges do
        if entry.key == event.key then
          entry.key = nil
          entry.control:holdOpen(false)
        end
      end
    end,
  })

  bound = registrations.connect(context, 'desktop/chords/bindings', specs.list { start = run, nudge = nudge })

  frames:onDraw(context, {
    phase = 'feedback',
    run = function(pass: Pass): ()
      local entry = current
      if entry == nil or not entry.control.session.live then
        return
      end
      local target = entry.control.session.target
      local state = target:state()
      local pose = state.pose
      if pose == nil or target.dead then
        return
      end
      local surface = target.surface
      local width = if surface and surface.width then surface.width else state.scale or 0
      local height = if surface and surface.height then surface.height else width
      local text = readout.text(entry.state, entry.amount)
      local transform = readout.place(pose, width, height, head(), UP)
      passState.withRestore(pass, function(): ()
        pass:transform(follower:shared())
        shared.draw(pass, transform, text, themes:current().colors, lovr.graphics.getDefaultFont())
      end)
    end,
  })
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/chords',
  requires = {
    interaction.capability,
    selectionContract.capability,
    frameContract.capability,
    theme.capability,
  },
  schema = config.schema,
  init = init,
}
