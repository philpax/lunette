-- Slides the outgoing workspace out and the incoming one in, along the direction between their cells. The switch itself
-- happens at once. While the slide runs, hide effects keep the incoming panels out of the scene and away from input, and
-- the plugin draws both sets displaced, so no panel's pose changes. See README.md.
local plugin = require '@lunette-plugin'
local accessibility = require '@lunette-contracts/accessibility'
local frame = require '@lunette-contracts/frame'
local grid = require '@lunette-contracts/workspace-grid'
local panels = require '@lunette-contracts/panels'
local contract = require '@lunette-contracts/workspace-slide'
local uiHost = require '@lunette-contracts/ui-host'
local workspaces = require '@lunette-contracts/workspaces'
local passState = require '@lunette-plugins/graphics/pass-state'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local headView = require '@lunette-plugins/session/head-view'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local config = require '@self/config'
local motion = require '@self/private/motion'

type Id = workspaces.Id
type Surface = workspaces.Panel

export type Config = config.Config
export type Settings = config.Settings

type Slide = {
  read to: Id,
  read outgoing: { Surface },
  read incoming: { Surface },
  -- From the outgoing workspace to the incoming one, in the workspace frame.
  read direction: vector,
  elapsed: number,
}

type Drawing = { read surface: Surface, read pose: Mat4, read opacity: number, read distance: number }

-- After the panels, among which the drawings are depth-tested.
local DRAW_ORDER = 10

local function build(context: plugin.Context, settings: Settings): contract.Service
  local frames: frame.Service = context:require(frame.capability)
  local service: workspaces.Service = context:require(workspaces.capability)
  local cells: grid.Service = context:require(grid.capability)
  local registry: panels.Service = context:require(panels.capability)
  local toolkit = plugin.connectOptional(context, 'desktop/workspace-slide/toolkit', uiHost.capability)
  local comfort = plugin.connectOptional(context, 'desktop/workspace-slide/accessibility', accessibility.capability)
  local workspace = workspaceFrame.follow(context, 'desktop/workspace-slide/workspace-frame')

  local current: Slide? = nil
  -- The effects that keep the incoming panels hidden. They belong to this plugin's owners, so its end shows the panels.
  local holds: { [Surface]: plugin.Effect } = {}
  -- Whether a switch of this plugin's own is in progress, whose notifications end nothing.
  local switching = false

  local function finish(): ()
    current = nil
    local held = holds
    holds = {}
    for _, effect in held do
      effect:dispose()
    end
  end

  local function hold(surface: Surface): ()
    if surface.kind ~= nil then
      for _, panel in registry:all() do
        if (panel :: any) == surface then
          holds[surface] = panel:hide(context)
          return
        end
      end
      return
    end
    local connection = toolkit()
    holds[surface] = if connection then connection.service:hideSurface(connection.owner, surface) else nil
  end

  -- The panels that show once nothing of this plugin's hides them. Another plugin's hide, such as the Hide panels action,
  -- stays in force, so its panels do not slide in only to vanish.
  local function revealed(surfaces: { Surface }): { Surface }
    local result: { Surface } = {}
    for _, surface in surfaces do
      local effect = holds[surface]
      if effect then
        holds[surface] = nil
        effect:dispose()
        if not surface.hidden then
          hold(surface)
          table.insert(result, surface)
        end
      end
    end
    return result
  end

  local function shown(id: Id): { Surface }
    local result: { Surface } = {}
    for _, surface in service:members(id) do
      if not surface.hidden and not surface.dead then
        table.insert(result, surface)
      end
    end
    return result
  end

  local function still(): boolean
    local connection = comfort()
    return settings.duration == 0
      or settings.distance == 0
      or (connection ~= nil and connection.service.settings:get().reducedMotion)
  end

  -- The direction between two cells as the user sees the grid: x to the right, y up, and z towards the user.
  local function directionOf(from: vector?, to: vector?): vector?
    local view = headView.read(workspace)
    if not from or not to or not view or from == to then
      return nil
    end
    local offset = to - from
    return vector.normalize(view.right * offset.x + vector.pack(0, offset.y, 0) - view.forward * offset.z)
  end

  -- The panels that the switch hid. One that came along, such as a panel that the user holds, still shows in place.
  local function departed(surfaces: { Surface }): { Surface }
    local result: { Surface } = {}
    for _, surface in surfaces do
      if surface.hidden then
        table.insert(result, surface)
      end
    end
    return result
  end

  local function begin(to: Id, direction: vector?, before: { Surface }, incoming: { Surface }): ()
    local outgoing = departed(before)
    if direction and (#outgoing > 0 or #incoming > 0) then
      current = { to = to, outgoing = outgoing, incoming = incoming, direction = direction, elapsed = 0 }
    else
      finish()
    end
  end

  -- Runs a switch whose notifications this plugin expects, and shows the final state when it raises.
  local function switch(run: () -> ()): ()
    switching = true
    local ok, failure = pcall(run)
    switching = false
    if not ok then
      finish()
      error(failure, 0)
    end
  end

  local function activate(id: Id): (boolean, string?)
    finish()
    local before = service:active().id
    local direction = if still() then nil else directionOf(cells:cell(before), cells:cell(id))
    if id == before or not direction then
      return service:activate(id)
    end
    local outgoing, members = shown(before), service:members(id)
    local ok, reason = false, nil :: string?
    switch(function(): ()
      -- Held before the switch, so the panels do not show between the two and take focus or input.
      for _, surface in members do
        hold(surface)
      end
      ok, reason = service:activate(id)
      if ok then
        begin(id, direction, outgoing, revealed(members))
      else
        finish()
      end
    end)
    return ok, reason
  end

  local function create(cell: vector): (workspaces.Workspace?, string?)
    finish()
    local before = service:active().id
    local direction = if still() then nil else directionOf(cells:cell(before), cell)
    local outgoing = shown(before)
    local made: workspaces.Workspace?, reason: string? = nil, nil
    switch(function(): ()
      made, reason = grid.create(service, cells, cell)
      if made then
        begin(made.id, direction, outgoing, {})
      end
    end)
    return made, reason
  end

  -- Any other change of the workspaces, such as a second switch, takes effect in full.
  service:onChanged(context, {
    run = function(): ()
      if not switching then
        finish()
      end
    end,
  })

  frames:onUpdate(context, {
    phase = 'scene',
    -- Before the panels update, so the panels that a finished slide shows are drawn in the same frame.
    order = -200,
    run = function(dt: number): ()
      local slide = current
      if slide then
        slide.elapsed += dt
        if slide.elapsed >= settings.duration then
          finish()
        end
      end
    end,
  })

  local function draw(pass: Pass, slide: Slide): ()
    local progress = slide.elapsed / settings.duration
    local travel = motion.travel(progress)
    local connection = toolkit()
    local host = if connection then connection.service else nil
    local eye = workspace:pointToFrame(vector.pack(lovr.headset.getPosition 'head'))
    local entries: { Drawing } = {}
    local function add(surfaces: { Surface }, offset: vector, opacity: number): ()
      for _, surface in surfaces do
        local pose = surface.pose
        if pose then
          local at = lovr.math.mat4():translate(offset):mul(pose)
          local distance = vector.magnitude(vector.pack(at:getPosition()) - eye)
          table.insert(entries, { surface = surface, pose = at, opacity = opacity, distance = distance })
        end
      end
    end
    add(slide.outgoing, slide.direction * (-settings.distance * travel), motion.outgoing(progress))
    add(slide.incoming, slide.direction * (settings.distance * (1 - travel)), motion.incoming(progress))
    -- Translucent panels blend over what is drawn before them, so the farthest come first.
    table.sort(entries, function(a: Drawing, b: Drawing): boolean
      return a.distance > b.distance
    end)
    pass:transform(workspace:shared())
    for _, entry in entries do
      if entry.surface.kind ~= nil then
        registry:drawAt(entry.surface, pass, entry.pose, 1, entry.opacity)
      end
      if host then
        host:drawAt(entry.surface, pass, entry.pose, 1, entry.opacity)
      end
    end
  end

  frames:onDraw(context, {
    phase = 'scene',
    order = DRAW_ORDER,
    run = function(pass: Pass): ()
      local slide = current
      if slide and not protected.call('workspace slide: draw', passState.withRestore, pass, draw, pass, slide) then
        finish()
      end
    end,
  })

  return {
    activate = function(_self: contract.Service, id: Id): (boolean, string?)
      return activate(id)
    end,
    create = function(_self: contract.Service, cell: vector): (workspaces.Workspace?, string?)
      return create(cell)
    end,
    running = function(_self: contract.Service): boolean
      return current ~= nil
    end,
  }
end

local function define(): plugin.Definition<Config>
  return plugin.provider<<Config, Settings, contract.Service>>({
    name = 'desktop/workspace-slide',
    capability = contract.capability,
    requires = {
      frame.capability,
      workspaces.capability,
      grid.capability,
      panels.capability,
    },
    schema = config.schema,
    build = build,
  }).definition
end

return { definition = define }
