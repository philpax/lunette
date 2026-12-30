-- Shows the mouse and keyboard bindings that do something now on a panel in VR, from the bindings service's own listing, so
-- it follows the configuration and the plugins that run. The list follows what the cursor is on, the selection, and a
-- manipulation that the mouse or the keyboard drives. The panel says whether lunette has the mouse and keyboard and what
-- the keys go to. It is open until the user closes it. See README.md.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local focus = require '@lunette-contracts/focus'
local interaction = require '@lunette-contracts/interaction'
local frame = require '@lunette-contracts/frame'
local menu = require '@lunette-contracts/menu'
local selection = require '@lunette-contracts/selection'
local theme = require '@lunette-contracts/theme'
local uiComponents = require '@lunette-contracts/ui-components'
local uiHost = require '@lunette-contracts/ui-host'
local toggle = require '@lunette-plugins/menu/toggle'
local ui = require '@lunette-plugins/ui/react'
local config = require '@self/config'
local activity = require '@self/private/activity'
local content = require '@self/private/content'
local notation = require '@self/private/notation'
local status = require '@self/private/status'
local view = require '@self/private/view'

export type Config = config.Config
export type Settings = config.Settings

-- The panel's name, which placement memory and the properties store remember it by.
local NAME = 'desktop/bindings'

-- Seconds a manipulation lasts before the panel shows its bindings. A press that moves nothing is shorter than the first,
-- and a wheel notch or a nudge, which the interaction service holds open for the next one, is shorter than the second.
local GRABBED = 0.2
local PASSING = 0.6

-- LÖVR's numbers for the buttons that bindings name.
local BUTTONS: { [number]: bindings.MouseControl } = { 'primary', 'secondary', 'middle' }

-- Seconds between two readings of what the keys go to and of what the user can act on. No signal covers either.
local INTERVAL = 0.1

-- Seconds that what the user can act on stays the same before the list follows it, so that the cursor crosses a panel or a
-- gap without a change.
local SETTLED = 0.2

local function init(context: plugin.Context, settings: Settings): ()
  local host: uiHost.Service = context:require(uiHost.capability)
  local components: uiComponents.Service = context:require(uiComponents.capability)
  local menus: menu.Service = context:require(menu.capability)
  local frames: frame.Service = context:require(frame.capability)
  local service: bindings.Service = context:require(bindings.capability)
  local focused: focus.Service = context:require(focus.capability)
  local themes: theme.Service = context:require(theme.capability)
  local pointing: interaction.Service = context:require(interaction.capability)
  local selected = plugin.connectOptional(context, NAME .. '/selection', selection.capability)

  local function entered(name: bindings.Context): boolean
    return service:entered(name, 'keyboardMouse')
  end
  local function any(names: { bindings.Context }): boolean
    for _, name in names do
      if entered(name) then
        return true
      end
    end
    return false
  end
  local function offered(id: string): boolean
    return service:offered(id, 'keyboardMouse')
  end

  local function leader(current: bindings.Listing): string
    for _, listed in current.bindings do
      local described = listed.keyboardMouse
      if listed.id == 'bindings.leader' and described then
        return notation.of(described, current.modifier)
      end
    end
    return 'the leader'
  end

  -- What the user can act on now.
  local function situated(current: bindings.Listing): content.Situation
    local under = pointing:under 'mouse'
    local connection = selected()
    local picked = if connection then connection.service else nil
    local members = if picked then picked:targets() else {}
    local target = if picked and under then picked:forSurface(under.panel) else nil
    local onMember = picked ~= nil and target ~= nil and picked:selected(target)
    return {
      surface = if under then under.class else 'empty',
      subject = if #members > 0 and (under == nil or onMember)
        then (if #members > 1 then 'The selection' else 'The selected panel')
        elseif under then 'This panel'
        else 'Everything here',
      -- While the host desktop has an input whole, lunette takes only what follows the leader.
      detail = if service:claimed 'mouse' == 'host'
        then 'After ' .. leader(current)
        elseif service:claimed 'keys' == 'host' then 'Keys after ' .. leader(current)
        else '',
      entered = entered,
      offered = offered,
    }
  end

  -- What a manipulation's view says it is for. A session that moves no panel, such as the open cube switcher's, speaks
  -- for itself.
  local function manipulated(): string
    local pointer = pointing:pointerOf 'mouse'
    local session = if pointer then pointer.session else nil
    local moves = any(content.CERTAIN) or (session ~= nil and session.target.supports.pose == true)
    return if moves then 'While moving a panel' else ''
  end

  -- The bindings, until they change, the view of those that apply outside a manipulation, and what it was made for.
  local listing: bindings.Listing? = service:list()
  local general = content.general(listing :: bindings.Listing, situated(listing :: bindings.Listing))
  local made = content.signature(listing :: bindings.Listing, situated(listing :: bindings.Listing))
  local detail = ui.store(general.detail)
  local columns = {}
  for index = 1, content.COLUMNS do
    columns[index] = ui.store(general.groups[index])
  end
  local lights: { { ui.WritableStore<view.Light> } } = {}
  -- Every line has its light before the panel renders it.
  local function lengthen(count: number): ()
    for index = 1, content.COLUMNS do
      local column = lights[index] or {}
      lights[index] = column
      for line = #column + 1, count do
        column[line] = ui.store('none' :: view.Light)
      end
    end
  end
  lengthen(content.height(general))
  local using = activity.new()
  -- The view that the panel is turning into, and the next column to show it. One column turns in each frame, because a
  -- view changes as the user grabs a panel, when a long frame would show.
  local turning: { read to: content.View, column: number }? = nil
  local height = ui.store(content.height(general))
  -- The most lines that a view has needed, without a selection and with one. The panel keeps room for them, so that it
  -- does not change size as the cursor moves.
  local tallest: { [boolean]: number } = {}
  local size = ui.store(themes:current().type.value.size)
  local lines = ui.store({ capture = '', keys = '', capturing = false } :: view.Status)
  local panel: uiHost.Panel? = nil
  local control: toggle.Toggle

  -- Whether the view is a manipulation's, whether a context changed since it was made, and how long the current
  -- manipulation has lasted.
  local manipulating, stale = false, false
  local lasted = 0
  local sinceStatus = INTERVAL

  -- The situation that the next general view waits for, and for how long it has lasted.
  local awaited, waited = '', 0
  local sinceGlance = 0

  local function fit(view: content.View, keep: boolean): ()
    local picking = entered 'selection'
    local needed = math.max(tallest[picking] or 0, content.height(view), if keep then height:get() else 0)
    if not keep then
      tallest[picking] = needed
    end
    lengthen(needed)
    height:set(needed)
  end
  fit(general, false)

  local function holding(): boolean
    for _, use in using.uses do
      if use.held then
        return true
      end
    end
    return false
  end

  -- Answers whether what the user can act on has changed and settled. A held key or button keeps the list, so that the line
  -- it lights stays where it is.
  local function moved(current: bindings.Listing, dt: number): boolean
    sinceGlance += dt
    if sinceGlance < INTERVAL then
      return false
    end
    local signature = content.signature(current, situated(current))
    waited = if signature == awaited then waited + sinceGlance else 0
    awaited, sinceGlance = signature, 0
    return signature ~= made and waited >= SETTLED and not holding()
  end

  local function turn(): ()
    local current = turning
    if current == nil then
      return
    end
    columns[current.column]:set(current.to.groups[current.column])
    detail:set(current.to.detail)
    current.column += 1
    using.changed = true
    if current.column > content.COLUMNS then
      turning = nil
    end
  end

  local function refreshView(dt: number): ()
    local certain = any(content.CERTAIN)
    lasted = if certain or any(content.PASSING) then lasted + dt else 0
    local wanted = lasted >= (if certain then GRABBED else PASSING)
    local current = listing or service:list()
    local relisted = listing == nil
    listing = current
    if wanted then
      if not manipulating or stale or relisted then
        local situation = situated(current)
        local view = content.manipulation(current, {
          surface = situation.surface,
          subject = situation.subject,
          detail = manipulated(),
          entered = entered,
          offered = offered,
        })
        fit(view, true)
        turning = { to = view, column = 1 }
      end
    elseif manipulating or relisted or moved(current, dt) then
      local situation = situated(current)
      made = content.signature(current, situation)
      general = content.general(current, situation)
      fit(general, false)
      turning = { to = general, column = 1 }
    end
    stale, manipulating = false, wanted
  end

  -- Lights the inputs in use, and the names of their actions.
  local function relight(): ()
    local modifier = (listing or service:list()).modifier
    for index, column in columns do
      local shown = column:get().lines
      local named: { [string]: boolean } = {}
      local lit: { [number]: boolean } = {}
      for line, entry in shown do
        for _, input in entry.inputs do
          if activity.using(using, input, modifier) then
            lit[line], named[entry.action] = true, true
          end
        end
      end
      for line, store in lights[index] do
        local entry = shown[line]
        store:set(
          if lit[line] then 'both' elseif entry and entry.title and named[entry.action] then 'title' else 'none'
        )
      end
    end
  end

  -- Whether an event is a gesture of lunette's, rather than one that the host desktop takes.
  local function ours(route: bindings.Route): boolean
    return service:armed() or service:claimed(route) ~= 'host'
  end
  -- These read each event before the broker spends the leader, and consume none.
  frames:onKey(context, {
    phase = 'binding',
    order = -1000000,
    run = function(event: frame.HostKeyEvent): boolean?
      if panel and not event.isRepeat and ours 'keys' then
        activity.key(using, event.key, service:modifiers())
      end
      return nil
    end,
  })
  frames:onKeyRelease(context, {
    phase = 'binding',
    order = -1000000,
    run = function(event: frame.HostKeyRelease): ()
      activity.release(using, 'key', event.key)
    end,
  })
  frames:onMouse(context, {
    phase = 'binding',
    order = -1000000,
    run = function(event: frame.HostMouseEvent): boolean?
      if event.kind == 'move' then
        activity.move(using, event.dx, event.dy)
      elseif event.kind == 'release' then
        local control = BUTTONS[event.button]
        if control then
          activity.release(using, 'mouse', control)
        end
      elseif panel then
        local control: bindings.MouseControl? = if event.kind == 'wheel' then 'wheel' else BUTTONS[event.button]
        local under = pointing:under 'mouse'
        if control and ours 'mouse' then
          activity.button(using, control, service:modifiers(), if under then under.class else 'empty')
        end
      end
      return nil
    end,
  })

  local function holder(): status.Holder
    local sink = focused:focusedSink()
    if sink == nil and focused:focusedSurface() then
      return { kind = 'panel' }
    elseif sink == nil then
      return { kind = 'none' }
    elseif sink.domain == 'host' then
      return { kind = 'host' }
    end
    for _, window in lunette.windows() do
      if window.sink == sink then
        return { kind = 'window', name = window.title or window.appId }
      end
    end
    return { kind = 'window' }
  end

  local function chord(): string?
    for _, listed in service:list().bindings do
      local described = listed.keyboardMouse
      if listed.entry == 'native/capture' and described then
        return notation.of(described, 'logo')
      end
    end
    return nil
  end

  local function refreshStatus(): ()
    local state = lunette.inputCapture()
    local before = lines:get()
    local capture = status.capture(state, if state.state ~= 'pending' then chord() else nil)
    local keys = status.keys(entered 'key-routing', service:claimed 'keys', holder())
    if capture ~= before.capture or keys ~= before.keys then
      lines:set { capture = capture, keys = keys, capturing = state.state ~= 'inactive' }
    end
  end

  service:onChanged(context, {
    run = function(change: bindings.Change): ()
      if change == 'listing' then
        listing = nil
      else
        stale = true
      end
    end,
  })
  themes:onChanged(context, {
    run = function(current: theme.Theme): ()
      size:set(current.type.value.size)
    end,
  })
  frames:onUpdate(context, {
    phase = 'overlay',
    run = function(dt: number): ()
      if panel == nil then
        return
      end
      refreshView(dt)
      turn()
      activity.advance(using, dt)
      if using.changed then
        using.changed = false
        relight()
      end
      sinceStatus += dt
      if sinceStatus >= INTERVAL then
        sinceStatus = 0
        refreshStatus()
      end
    end,
  })

  control = toggle.attach(context, menus, {
    id = NAME,
    label = 'Mouse and keyboard',
    group = 'System',
    visible = settings.visible,
    show = function(requested: boolean): ()
      refreshView(0)
      refreshStatus()
      local made = host:newPanel(context, {
        name = NAME,
        persistenceKey = 'bindings',
        openReason = if requested then 'explicit' else 'restore',
        opens = { distance = settings.distance, drop = settings.drop },
        -- The mouse passes over it on the way to a window, and it takes no keys itself.
        passive = true,
      })
      ui.mount(
        made,
        view.Panel {
          detail = detail,
          columns = columns,
          lights = lights,
          status = lines,
          height = height,
          size = size,
          toggleCapture = function(): ()
            -- The native state decides, because the chord and the automatic releases change it too.
            if lunette.inputCapture().state == 'inactive' then
              lunette.startInputCapture()
            else
              lunette.stopInputCapture()
            end
          end,
          close = function(): ()
            control:set(false)
          end,
        },
        { components = components, owner = context }
      )
      panel = made
    end,
    reopen = function(): boolean
      local current = panel
      if current and not current.dead and current.hidden then
        current:requestOpen()
        return true
      end
      return false
    end,
    hide = function(): ()
      local current = panel
      panel = nil
      if current then
        current:destroy()
      end
    end,
  })

  service:register(context, {
    name = 'toggle',
    title = 'Show or hide this list',
    description = 'Shows the mouse and keyboard bindings on a panel, or hides them.',
    context = 'always',
    keyboardMouse = { inputs = { { kind = 'key', controls = { '/' }, modifiers = { 'lunette' } } } },
    run = function(_press: bindings.Press): ()
      control:toggle()
    end,
  })
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/bindings',
  schema = config.schema,
  requires = {
    bindings.capability,
    focus.capability,
    frame.capability,
    interaction.capability,
    menu.capability,
    theme.capability,
    uiHost.capability,
    uiComponents.capability,
  },
  init = init,
}
