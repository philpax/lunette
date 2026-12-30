-- Shows workspaces as miniatures in a three-dimensional grid of tiles, moves a cursor across it, and switches to the
-- workspace at the cursor or creates one there. While it is open, a session of the interaction service holds key routing
-- and one surface takes every ray, so no key, press, or hover reaches anything else. Everything that the open switcher
-- holds belongs to that session and to this plugin's owner, and `close` releases all of it. See README.md.
local plugin = require '@lunette-plugin'
local accessibility = require '@lunette-contracts/accessibility'
local frameContract = require '@lunette-contracts/frame'
local gridContract = require '@lunette-contracts/workspace-grid'
local interaction = require '@lunette-contracts/interaction'
local menu = require '@lunette-contracts/menu'
local panelsContract = require '@lunette-contracts/panels'
local selection = require '@lunette-contracts/selection'
local slideContract = require '@lunette-contracts/workspace-slide'
local surfaces = require '@lunette-contracts/surfaces'
local theme = require '@lunette-contracts/theme'
local uiHost = require '@lunette-contracts/ui-host'
local workspaces = require '@lunette-contracts/workspaces'
local cleanup = require '@lunette-plugins/lifecycle/cleanup'
local passState = require '@lunette-plugins/graphics/pass-state'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local registrations = require '@lunette-plugins/input/binding-registrations'
local headView = require '@lunette-plugins/session/head-view'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local config = require '@self/config'
local contents = require '@self/private/contents'
local depth = require '@self/private/depth'
local drawing = require '@self/private/drawing'
local meshes = require '@self/private/meshes'
local presses = require '@self/private/presses'
local specs = require '@self/private/specs'
local states = require '@self/private/state'
local target = require '@self/private/target'
local volume = require '@self/private/volume'
local withholding = require '@self/private/withholding'

type Control = interaction.SessionControl
type Open = states.Open
type Pointer = interaction.Pointer
type Surface = interaction.Surface

export type Config = config.Config
export type Settings = config.Settings

local NAME = 'desktop/workspace-cube'
-- Above every surface but the recovery panel's.
local PRIORITY = 500
-- How far along a ray, in metres, a ray that meets no tile lands on the darkened scene.
local ELSEWHERE = 3
-- Seconds between rebuilds of the contents, which follow a client that resizes itself.
local REFRESH = 0.25
-- How fast the volume follows the cursor, as the rate of an exponential approach, and where the approach ends.
local SCROLL_RATE, SCROLLED = 14, 0.002
local SNAP: interaction.Haptic = table.freeze { strength = 0.35, duration = 0.015 }
local KEYS: { [string]: vector } = {
  left = vector.pack(-1, 0, 0),
  right = vector.pack(1, 0, 0),
  up = vector.pack(0, 1, 0),
  down = vector.pack(0, -1, 0),
  a = vector.pack(-1, 0, 0),
  d = vector.pack(1, 0, 0),
  w = vector.pack(0, 1, 0),
  s = vector.pack(0, -1, 0),
  pageup = vector.pack(0, 0, -1),
  pagedown = vector.pack(0, 0, 1),
}

local function init(context: plugin.Context, settings: Settings): ()
  local frames: frameContract.Service = context:require(frameContract.capability)
  local pointers: interaction.Service = context:require(interaction.capability)
  local offered: surfaces.Service = context:require(surfaces.capability)
  local themes: theme.Service = context:require(theme.capability)
  local service: workspaces.Service = context:require(workspaces.capability)
  local cells: gridContract.Service = context:require(gridContract.capability)
  local registry: panelsContract.Service = context:require(panelsContract.capability)
  local toolkit = plugin.connectOptional(context, NAME .. '/toolkit', uiHost.capability)
  local comfort = plugin.connectOptional(context, NAME .. '/accessibility', accessibility.capability)
  local selections = plugin.connectOptional(context, NAME .. '/selection', selection.capability)
  local slides = plugin.connectOptional(context, NAME .. '/slide', slideContract.capability)
  local workspace = workspaceFrame.follow(context, NAME .. '/workspace-frame')

  local shape: volume.Shape =
    { tile = settings.tile, pitch = settings.tile + settings.gap, thinning = settings.thinning }
  local held = target.new()
  local open: Open? = nil
  local surface: Surface
  local bound: registrations.Set
  local input: presses.Presses
  -- Hears the switcher open and close, for the mark on its menu action.
  local opened: (boolean) -> () = function(_open: boolean): () end

  local function close(): ()
    local state = open
    if not state then
      return
    end
    open = nil
    (surface :: any).dead = true
    local press, control, suppression = state.press, state.control, state.suppression
    state.press, state.control, state.suppression = nil, nil, nil
    -- Each step runs whatever the others do, so a failure never leaves the keys or a pointer held.
    cleanup.run('workspace cube: close', {
      function(): ()
        if press and press.kind == 'pointer' and press.control and press.control ~= control then
          press.control:cancel 'user'
        end
      end,
      function(): ()
        if control then
          control:cancel 'user'
        end
      end,
      function(): ()
        if suppression then
          suppression:dispose()
        end
      end,
      function(): ()
        input.touches:reset()
      end,
      function(): ()
        opened(false)
      end,
    })
  end

  -- Closes the switcher when a step of it raises, so a fault never leaves it holding input. The error is reported once.
  local function guarded<A...>(what: string, run: (A...) -> (), ...: A...): ()
    if not protected.call('workspace cube: ' .. what, run, ...) then
      close()
    end
  end

  local function comfortable(): accessibility.Settings
    local connection = comfort()
    return if connection then connection.service.settings:get() else accessibility.DEFAULTS
  end

  -- The panels of an open switcher that a choice still sends. One can close or leave workspaces meanwhile.
  local function sent(sending: workspaces.PanelList): { workspaces.Panel }
    local result: { workspaces.Panel } = {}
    for _, panel in sending do
      if service:canAssign(panel) then
        table.insert(result, panel)
      end
    end
    return result
  end

  local function statusOf(state: Open): string
    local entry = state.contents[state.cursor]
    if state.sending then
      local panels = sent(state.sending)
      local what = if #panels == 1 then 'the panel' else `{#panels} panels`
      if not entry then
        return `Send {what} to a new workspace`
      end
      local name = entry.name or 'the unnamed workspace'
      for _, panel in panels do
        if not service:memberships(panel)[entry.id] then
          return `Send {what} to {name}`
        end
      end
      return `Leave {what} in {name}`
    end
    if not entry then
      return 'New workspace'
    end
    local name = entry.name or 'the unnamed workspace'
    return if entry.id == service:active().id then `Stay in {name}` else `Switch to {name}`
  end

  local function rebuild(state: Open): ()
    state.contents = contents.build(service, cells, drawing.room(shape))
    state.age = 0
  end

  -- Moves the cursor to a cell, with a pulse in the hand that moved it.
  local function move(state: Open, cell: vector, pointer: Pointer?): ()
    if cell == state.cursor or not gridContract.isCell(cell) then
      return
    end
    state.cursor = cell
    if pointer and comfortable().haptics then
      pointer:vibrate(SNAP)
    end
    local connection = comfort()
    if connection then
      connection.service:announce(connection.owner, { text = statusOf(state), politeness = 'polite' })
    end
  end

  -- Closes before the switch, so the workspace that shows takes keyboard focus as after any other switch.
  local function choose(state: Open): ()
    local cell = state.cursor
    close()
    if state.sending then
      local panels = sent(state.sending)
      local destination = cells:at(cell)
      if #panels == 0 then
        return
      elseif destination then
        service:assignMany(panels, destination)
      else
        gridContract.assignToNew(service, cells, cell, panels)
      end
      return
    end
    local connection = slides()
    local slide = if connection then connection.service else nil
    local id = cells:at(cell)
    if id == service:active().id then
      return
    elseif id then
      if slide then
        slide:activate(id)
      else
        service:activate(id)
      end
    elseif slide then
      slide:create(cell)
    else
      gridContract.create(service, cells, cell)
    end
  end

  input = presses.new {
    context = context,
    interaction = pointers,
    shape = shape,
    open = function(): Open?
      return open
    end,
    move = move,
    choose = choose,
    close = close,
    guarded = guarded,
  }

  local function onKey(_control: Control, event: frameContract.HostKeyEvent): ()
    local state = open
    if not state then
      return
    end
    guarded('key', function(): ()
      local offset = KEYS[event.key]
      if offset and bound:applies('step', 'keyboardMouse') then
        input.step(state, offset)
      elseif event.isRepeat then
        return
      elseif (event.key == 'return' or event.key == 'kpenter') and bound:applies('choose', 'keyboardMouse') then
        choose(state)
      elseif event.key == 'o' and table.find(event.modifiers :: any, bound:modifier()) then
        close()
      end
    end)
  end

  -- Opens the switcher to go to a workspace, or to send panels to one.
  local function show(sending: workspaces.PanelList?): ()
    local view = headView.read(workspace)
    local position = if view then view.position else vector.pack(0, 1.5, 0)
    local forward = if view then view.forward else vector.pack(0, 0, -1)
    local middle = position + forward * settings.distance - vector.pack(0, settings.drop, 0)
    local toRuntime =
      lovr.math.newMat4(workspace:shared()):translate(middle):rotate(math.atan2(-forward.x, -forward.z), 0, 1, 0)
    local cell = cells:cell(service:active().id) or vector.zero
    local state = states.new(cell, toRuntime, vector.pack(0, settings.drop, settings.distance), sending)
    -- Another session can hold key routing, such as a drag of a panel, and the switcher then stays closed.
    local control = pointers:begin(context, {
      target = held,
      keyRouting = true,
      onKey = onKey,
      onInput = input.follow,
      -- Escape, the end of host input capture, and a change of the workspace frame end the session.
      onEnded = function(ended: Control, _ending: interaction.Ending): ()
        if open and open.control == ended then
          close()
        end
      end,
    })
    if not control then
      return
    end
    state.control = control
    open = state;
    (surface :: any).dead = false
    guarded('open', function(): ()
      local connection = toolkit()
      state.suppression =
        withholding.acquire(context, pointers, surface, if connection then connection.service else nil)
      rebuild(state)
      volume.tiles(shape, state.focus, state.cursor, state.eye, state.contents, state.tiles)
      opened(true)
    end)
  end

  local function toggle(): ()
    if open then
      close()
    else
      show()
    end
  end

  -- The panels that go together with a panel, or nil when they cannot change workspaces.
  local function together(panel: workspaces.Panel?): workspaces.PanelList?
    local connection = selections()
    return if panel then workspaces.together(service, if connection then connection.service else nil, panel) else nil
  end

  local function pointed(): workspaces.PanelList?
    local under = pointers:under('mouse', true)
    return together(if under then under.panel else nil)
  end

  bound = registrations.connect(
    context,
    NAME .. '/bindings',
    specs.list {
      toggle = toggle,
      send = function(): ()
        local panels = pointed()
        if open then
          close()
        elseif panels then
          show(panels)
        end
      end,
      sendable = function(): boolean
        return pointed() ~= nil
      end,
      open = function(): boolean
        return open ~= nil
      end,
    }
  )

  surface = {
    kind = nil,
    dead = true,
    grabbable = false,
    pickPriority = PRIORITY,
    -- Meets every ray, at a tile or on the darkened scene, so nothing else is hovered or pressed. A hit's x is the tile's
    -- place in the list of tiles, or 0 elsewhere.
    raycast = function(
      _self: Surface,
      origin: vector,
      direction: vector,
      _backFace: boolean?
    ): (number?, number?, number?)
      local state = open
      if not state then
        return nil, nil, nil
      end
      local from, along = states.ray(state, origin, direction)
      local tile, distance = volume.hit(shape, state.tiles, state.cursor, from, along)
      return if tile then table.find(state.tiles, tile) else 0, 0, distance or ELSEWHERE
    end,
    -- A press on a tile drags it, so the laser keeps its ray live rather than holding it still for a click.
    triggerDrags = function(_self: Surface, _x: number, _y: number): boolean
      return true
    end,
    onPointer = function(_self: Surface, event: interaction.PointerEvent): ()
      local state = open
      if not state then
        return
      elseif event.kind == 'leave' then
        state.hovered[event.pointer] = nil
      elseif event.kind == 'enter' or event.kind == 'move' then
        local tile = if event.x then state.tiles[event.x] else nil
        state.hovered[event.pointer] = if tile then tile.cell else nil
      end
    end,
  }
  offered:offer(context, {
    name = NAME,
    list = function(): { Surface }
      return if open then { surface } else {}
    end,
  })
  pointers:onEdge(context, {
    run = function(pointer: Pointer, sample: interaction.Input, edge: interaction.Edge): ()
      if open and edge.surface == surface then
        edge.consume()
        input.edge(pointer, sample, edge)
      end
    end,
    -- A pointer with a shorter reach than the darkened scene hits nothing there.
    miss = function(pointer: Pointer, sample: interaction.Input, missed: interaction.Miss): ()
      if open then
        missed.consume()
        input.edge(pointer, sample, missed)
      end
    end,
  })

  local function changed(): ()
    if open then
      open.age = nil
    end
  end
  service:onChanged(context, { run = changed })
  cells:onChanged(context, { run = changed })
  registry:onAdded(context, { run = changed })
  registry:onRemoved(context, { run = changed })

  local function advance(state: Open, dt: number): ()
    local age = state.age
    if age == nil or age >= REFRESH then
      rebuild(state)
    else
      state.age = age + dt
    end
    local left = state.cursor - state.focus
    if comfortable().reducedMotion or vector.magnitude(left) < SCROLLED then
      state.focus = state.cursor
    else
      state.focus += left * (1 - math.exp(-SCROLL_RATE * dt))
    end
    local headset = lovr.headset
    if headset and headset.isTracked 'head' then
      state.eye = states.point(state, vector.pack(headset.getPosition 'head'))
    end
    volume.tiles(shape, state.focus, state.cursor, state.eye, state.contents, state.tiles)
    depth.settle(state.depth)
    for pointer in state.hovered do
      if pointer.dead or pointer.hovered ~= surface then
        state.hovered[pointer] = nil
      end
    end
    if settings.touch then
      input.touches:update(dt, shape, state.tiles, state.cursor)
    end
  end
  frames:onUpdate(context, {
    phase = 'scene',
    -- After the panels, so a ray meets the tiles that this frame draws.
    order = 100,
    run = function(dt: number): ()
      local state = open
      if state then
        guarded('update', advance, state, dt)
      end
    end,
  })

  local made: meshes.Meshes? = nil
  local function shapes(): meshes.Meshes
    if not made then
      context:effect(function(): () -> ()
        local built, release = meshes.acquire()
        made = built
        return function(): ()
          made = nil
          release()
        end
      end)
    end
    return assert(made)
  end

  local function drawPanel(panel: workspaces.Panel, pass: Pass, pose: Mat4, scale: number, opacity: number): ()
    if panel.kind ~= nil then
      registry:drawAt(panel, pass, pose, scale, opacity)
      return
    end
    local connection = toolkit()
    if connection then
      connection.service:drawAt(panel, pass, pose, scale, opacity)
    end
  end

  local function draw(pass: Pass, state: Open): ()
    local hovered: { [vector]: boolean } = {}
    for _, cell in state.hovered do
      hovered[cell] = true
    end
    pass:transform(state.toRuntime)
    drawing.draw(pass, shapes(), {
      shape = shape,
      tiles = state.tiles,
      contents = state.contents,
      cursor = state.cursor,
      focus = state.focus,
      active = service:active().id,
      hovered = hovered,
      eye = state.eye,
      status = statusOf(state),
      dim = settings.dim,
      panels = settings.panels,
      colors = themes:current().colors,
      panel = drawPanel,
    })
  end
  frames:onDraw(context, {
    -- After the scene, which the switcher darkens, and before the beams and cursors that point at it.
    phase = 'overlay',
    run = function(pass: Pass): ()
      local state = open
      if state then
        guarded('draw', passState.withRestore, pass, draw, pass, state)
      end
    end,
  })

  context:child(plugin.consumer<<{}, {}>>({
    name = NAME .. '/menu',
    requires = { menu.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local menus = child:require(menu.capability)
      menus:registerPanelAction(child, {
        id = NAME .. '/send',
        label = 'Pick in the workspace cube',
        group = 'Workspace destinations',
        offers = function(panel: workspaces.Panel): boolean
          return service:canAssign(panel)
        end,
        disabledReason = function(panel: workspaces.Panel): string?
          return if together(panel) then nil else 'A selected panel cannot change workspaces.'
        end,
        run = function(panel: workspaces.Panel): ()
          close()
          show(together(panel))
        end,
      })
      local action = menus:register(child, {
        id = NAME,
        label = 'Workspace cube',
        group = menu.TOP,
        order = 1.6,
        selected = open ~= nil,
        run = toggle,
      })
      child:effect(function(): () -> ()
        opened = function(value: boolean): ()
          action:update { selected = value }
        end
        return function(): ()
          opened = function(_open: boolean): () end
        end
      end)
    end,
  }).definition)
end

return plugin.consumer<<Config, Settings>> {
  name = NAME,
  requires = {
    frameContract.capability,
    interaction.capability,
    surfaces.capability,
    theme.capability,
    workspaces.capability,
    gridContract.capability,
    panelsContract.capability,
  },
  schema = config.schema,
  init = init,
}
