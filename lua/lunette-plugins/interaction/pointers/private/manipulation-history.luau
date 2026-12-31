-- Makes the interaction service a producer for the history. It declares the manipulation kind, records the changed
-- components of each committed session, reports closed panels, and applies an entry as a session that commits at once
-- through the target's limits, reporting the state that the target settles on. A target without a stable identity
-- records nothing. The check finds a window or monitor subject through the panels service and a toolkit subject through
-- the surfaces service, which it connects to itself.

local plugin = require '@lunette-plugin'
local schema = require '@lunette-plugin/schema'
local contracts = require '@lunette-contracts/interaction'
local history = require '@lunette-contracts/history'
local panelsContract = require '@lunette-contracts/panels'
local surfacesContract = require '@lunette-contracts/surfaces'
local workspaces = require '@lunette-contracts/workspaces'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local sessions = require './sessions'

local manipulationHistory = {}

type Surface = contracts.Surface
type Target = contracts.Target
type TargetState = contracts.TargetState
type Component = contracts.Component

local POSE_ELEMENTS = 16
local VALUES = schema.object {
  -- The pose's sixteen elements in the order `Mat4:unpack(true)` answers them.
  pose = schema.optional(schema.array(schema.number(), { minLength = POSE_ELEMENTS, maxLength = POSE_ELEMENTS })),
  scale = schema.optional(schema.number { positive = true }),
  contentSize = schema.optional(schema.object {
    width = schema.number { minimum = 0 },
    height = schema.number { minimum = 0 },
  }),
  -- The curve and the axis in radians it bends about.
  curvature = schema.optional(schema.object {
    curve = schema.number(),
    axis = schema.number(),
  }),
}
export type Values = schema.Output<typeof(VALUES)>

local KIND = history.kind<<Values>> { name = 'lunette/manipulation', version = 2, schema = VALUES }
manipulationHistory.KIND = KIND

local VERBS: { [Component]: string } = { pose = 'move', scale = 'scale', contentSize = 'resize', curvature = 'bend' }
local ORDER: { Component } = { 'pose', 'scale', 'contentSize', 'curvature' }

-- What the producer needs from the interaction service of the same activation.
export type Host = {
  read context: plugin.Context,
  read targetFor: (Surface) -> Target?,
  read sessionOf: (Target) -> contracts.Session?,
  read begin: (plugin.Owner, Target) -> contracts.SessionControl?,
  -- The panels service while one is connected.
  read panels: () -> panelsContract.Service?,
  -- Commits the coalescing sessions, so an undo or a redo sees their changes in the history first.
  read settle: () -> (),
  -- Whether a committed resize of the target waits for its client, or, without a target, whether one waits that the
  -- history has not recorded yet.
  read waiting: (Target?) -> boolean,
  -- Runs once the target's waiting commit publishes, with the target's state then, or at once without one.
  read settled: (Target, (TargetState) -> ()) -> (),
}

export type Producer = {
  -- The history child activation, which registers the kind's handler and connects the producer while it runs.
  read definition: plugin.Definition<{}>,
  read committed: ({ read [number]: sessions.Change }, boolean, string?) -> (),
  read seen: (Surface) -> (),
  read removed: (Surface) -> (),
}

type Connection = {
  read service: history.Service,
  read owner: plugin.Context,
  -- The surfaces service while one is connected.
  read surfaces: () -> plugin.Connection<surfacesContract.Service>?,
  read workspaces: () -> plugin.Connection<workspaces.Service>?,
}

-- The stable identity of the panel a surface shows, or nil for a surface without one.
function manipulationHistory.subjectOf(surface: Surface): string?
  if surface.kind == 'window' then
    return 'window/' .. tostring(surface.source.id)
  elseif surface.kind == 'monitor' then
    return 'monitor/' .. surface.source.id
  end
  local key = surface.placementKey
  return if key then 'toolkit/' .. key else nil
end

local function valuesOf(state: TargetState): Values
  local pose = state.pose
  local size = state.contentSize
  local curvature = state.curvature
  return {
    pose = if pose then { pose:unpack(true) } else nil,
    scale = state.scale,
    contentSize = if size then { width = size.width, height = size.height } else nil,
    curvature = if curvature then { curve = curvature.curve, axis = curvature.axis } else nil,
  }
end

local function stateOf(values: Values): TargetState
  local pose = values.pose
  local size = values.contentSize
  local curvature = values.curvature
  return table.freeze {
    pose = if pose then lovr.math.newMat4():set(table.unpack(pose :: { number })) else nil,
    scale = values.scale,
    contentSize = if size then table.freeze { width = size.width, height = size.height } else nil,
    curvature = if curvature then table.freeze { curve = curvature.curve, axis = curvature.axis } else nil,
  }
end

-- A width in metres computed from a content size and a density can differ from the width that set the density in its
-- last place, and so can the curve of a toolkit panel, which follows its scale. Both compare within a relative
-- tolerance far below any change a user makes.
local TOLERANCE = 1e-9

local function near(first: number, second: number): boolean
  return math.abs(first - second) <= TOLERANCE * math.max(math.abs(first), math.abs(second))
end

-- Whether the target holds every component that the values name: exactly, apart from the tolerance of a scale and a
-- curve.
local function holds(values: Values, current: TargetState): boolean
  local pose = values.pose
  if pose then
    local held = current.pose
    if held == nil then
      return false
    end
    local elements = { held:unpack(true) }
    for index = 1, POSE_ELEMENTS do
      if elements[index] ~= pose[index] then
        return false
      end
    end
  end
  local size = values.contentSize
  if size then
    local held = current.contentSize
    if held == nil or held.width ~= size.width or held.height ~= size.height then
      return false
    end
  end
  local scale, held = values.scale, current.scale
  if scale ~= nil and (held == nil or not near(scale, held)) then
    return false
  end
  local curvature, bent = values.curvature, current.curvature
  return curvature == nil or (bent ~= nil and near(bent.curve, curvature.curve) and bent.axis == curvature.axis)
end

-- The values of the components that `applied` names, as the target holds them.
local function taken(applied: Values, current: TargetState): Values
  local held = valuesOf(current)
  return {
    pose = if applied.pose then held.pose or applied.pose else nil,
    scale = if applied.scale then held.scale or applied.scale else nil,
    contentSize = if applied.contentSize then held.contentSize or applied.contentSize else nil,
    curvature = if applied.curvature then held.curvature or applied.curvature else nil,
  }
end

-- The pose of an anchored change follows from its size, so the label leaves it out.
local function labelOf(surface: Surface, values: Values, anchored: boolean): string
  local verbs: { string } = {}
  -- A content size with a width is a change of density.
  local dense = values.scale ~= nil and values.contentSize ~= nil
  -- A curvature with a width is the scale's own, which keeps the bend.
  local scaled = values.scale ~= nil and not dense
  for _, component in ORDER do
    if
      (values :: { [string]: unknown })[component] == nil
      or (dense and component == 'scale')
      or (scaled and component == 'curvature')
      or (anchored and component == 'pose')
    then
      continue
    end
    table.insert(verbs, if dense and component == 'contentSize' then 'change density of' else VERBS[component])
  end
  local name = 'panel'
  if surface.kind == 'window' then
    name = surface.source.title or surface.source.appId or 'window'
  elseif surface.kind == 'monitor' then
    name = surface.source.name
  end
  local action = if #verbs > 1
    then table.concat(verbs, ', ', 1, #verbs - 1) .. ' and ' .. verbs[#verbs]
    else verbs[1] or 'change'
  return action .. ' ' .. name
end

-- A surface that is dead without being hidden has closed for good.
local function closed(surface: Surface): boolean
  return surface.dead and not surface.hidden
end

function manipulationHistory.new(host: Host): Producer
  local connection: Connection? = nil
  -- The surface of each subject seen in this activation. A closed surface leaves when its closure is reported.
  local known: { [string]: Surface } = {}

  local function current(): Connection?
    local active = connection
    return if active and active.owner:active() then active else nil
  end

  local function close(subject: string): ()
    known[subject] = nil
    local active = current()
    if active then
      active.service:close(active.owner, subject)
    end
  end

  -- Reports every known surface that has closed since it was seen. A toolkit panel reports no closure of its own.
  local function sweep(): ()
    for subject, surface in table.clone(known) do
      if closed(surface) then
        close(subject)
      end
    end
  end

  -- The surfaces that could show the subject: the panels for a window or monitor, and the offered surfaces for a
  -- toolkit panel. Nil while the service that lists them is not connected, so an absence proves nothing.
  local function candidates(subject: string): { Surface }?
    if string.find(subject, '^toolkit/') then
      local active = current()
      local surfaces = if active then active.surfaces() else nil
      return if surfaces then surfaces.service:all() else nil
    end
    local panels = host.panels()
    return if panels then (panels:all() :: any) :: { Surface } else nil
  end

  -- Answers the subject's surface, or nil and whether a connected service lists no surface for it.
  local function resolve(subject: string): (Surface?, boolean)
    local surface = known[subject]
    if surface then
      return surface, false
    end
    local listed = candidates(subject)
    if listed == nil then
      return nil, false
    end
    for _, candidate in listed do
      if not closed(candidate) and manipulationHistory.subjectOf(candidate) == subject then
        known[subject] = candidate
        return candidate, false
      end
    end
    return nil, true
  end

  -- A subject that no connected service lists has closed, such as a panel that closed while this producer was stopped.
  -- A surface that this activation has seen tells a hidden panel from a closed one, so a toolkit panel that its owner
  -- hides and stops offering is refused. Without the service that lists the subject, nothing proves it closed.
  local function check(application: history.Application<Values>): history.Readiness
    local subject = application.subject
    local surface, absent = resolve(subject)
    if surface == nil then
      return if absent then history.CLOSED else history.refused 'the panel is not available'
    elseif closed(surface) then
      known[subject] = nil
      return history.CLOSED
    elseif surface.hidden then
      local active = current()
      local workspace = if active then active.workspaces() else nil
      return history.refused(
        (if workspace then workspaces.otherWorkspaceReason(workspace.service, surface) else nil)
          or 'the panel is hidden'
      )
    elseif surface.transformLocked then
      return history.refused 'the panel is locked'
    end
    local target = host.targetFor(surface)
    if target == nil then
      return history.refused 'the panel cannot be moved'
    end
    -- A live session holds the target, so the entry waits until it ends.
    if host.sessionOf(target) then
      return history.refused 'the panel is being moved'
    end
    -- An undone or redone resize waits for its client, and its size is not settled until then.
    if host.waiting(target) then
      return history.refused 'the panel is resizing'
    end
    if not holds(application.from, target:state()) then
      return history.refused 'the panel has changed since'
    end
    return history.READY
  end

  -- A target can settle on other values than an entry applied, such as the size that a client commits in answer to an
  -- undone resize, so the entry then expects the values the target took.
  local function apply(application: history.Application<Values>, settled: history.Settled<Values>): ()
    local active = current()
    local surface = (resolve(application.subject))
    local target = if surface then host.targetFor(surface) else nil
    if active == nil or target == nil then
      error('the panel is not available', 0)
    end
    -- The provider's own context owns the session, because the history child does not depend on the provider.
    local control = host.begin(host.context, target)
    if control == nil then
      error('the panel refused the change', 0)
    end
    control:propose(stateOf(application.to), 'restore')
    control:commit()
    host.settled(target, function(state: TargetState): ()
      if not holds(application.to, state) then
        settled(taken(application.to, state))
      end
    end)
  end

  local definition = plugin.consumer<<{}, {}>>({
    name = 'interaction/history',
    requires = { history.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local service: history.Service = child:require(history.capability)
      local surfaces = plugin.connectOptional(child, 'interaction/history/surfaces', surfacesContract.capability)
      local workspace = plugin.connectOptional(child, 'interaction/history/workspaces', workspaces.capability)
      service:handle(child, KIND, {
        check = check,
        apply = apply,
        settle = host.settle,
        -- A committed resize is the newest change until the history records it, so no older entry applies first.
        pending = function(): string?
          return if host.waiting(nil) then 'a resize is waiting for its client' else nil
        end,
      })
      child:effect(function(): () -> ()
        local connected: Connection =
          table.freeze { service = service, owner = child, surfaces = surfaces, workspaces = workspace }
        connection = connected
        sweep()
        return function(): ()
          if connection == connected then
            connection = nil
          end
        end
      end)
    end,
  }).definition

  return table.freeze {
    definition = definition,
    -- An entry is recorded at the commit, with the state the target took.
    committed = function(changes: { read [number]: sessions.Change }, grouped: boolean, key: string?): ()
      local active = current()
      if active == nil then
        return
      end
      protected.call('interaction: history record', function(): ()
        local recorded: { history.Change } = {}
        local seen: { [string]: boolean } = {}
        local label = 'transform selection'
        sweep()
        for _, change in changes do
          local surface = change.target.surface
          local subject = if surface then manipulationHistory.subjectOf(surface) else nil
          if surface == nil or subject == nil or closed(surface) or seen[subject] then
            continue
          end
          local before, after = valuesOf(change.before), valuesOf(change.after)
          known[subject], seen[subject] = surface, true
          recorded[#recorded + 1] = history.change(KIND, { subject = subject, before = before, after = after })
          if not grouped then
            label = labelOf(surface, after, change.anchored == true)
          end
        end
        if #recorded > 0 then
          active.service:record(active.owner, { label = label, changes = recorded, coalesce = key })
        end
      end)
    end,
    seen = function(surface: Surface): ()
      local subject = manipulationHistory.subjectOf(surface)
      if subject and not closed(surface) then
        known[subject] = surface
      end
    end,
    removed = function(surface: Surface): ()
      local subject = manipulationHistory.subjectOf(surface)
      if subject then
        protected.call('interaction: history closure', function(): ()
          close(subject)
        end)
      end
    end,
  }
end

return manipulationHistory
