-- Shows the mouse and keyboard bindings on a panel in VR, from the bindings service's own listing, so it follows the
-- configuration and the plugins that run. The panel switches to the bindings of a manipulation while the mouse or the
-- keyboard drives one, and says whether lunette has the mouse and keyboard and what the keys go to. It is open until the
-- user closes it. See README.md.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local focus = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local menu = require '@lunette-contracts/menu'
local theme = require '@lunette-contracts/theme'
local uiComponents = require '@lunette-contracts/ui-components'
local uiHost = require '@lunette-contracts/ui-host'
local toggle = require '@lunette-plugins/menu/toggle'
local ui = require '@lunette-plugins/ui/react'
local config = require '@self/config'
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

-- Seconds between two readings of what the keys go to. No signal covers every claim on them.
local INTERVAL = 0.1

local function init(context: plugin.Context, settings: Settings): ()
  local host: uiHost.Service = context:require(uiHost.capability)
  local components: uiComponents.Service = context:require(uiComponents.capability)
  local menus: menu.Service = context:require(menu.capability)
  local frames: frame.Service = context:require(frame.capability)
  local service: bindings.Service = context:require(bindings.capability)
  local focused: focus.Service = context:require(focus.capability)
  local themes: theme.Service = context:require(theme.capability)

  -- The bindings, until they change, and the view of those that apply outside a manipulation.
  local listing: bindings.Listing? = service:list()
  local general = content.general(listing :: bindings.Listing)
  local detail = ui.store(general.detail)
  local columns = {}
  for index = 1, content.COLUMNS do
    columns[index] = ui.store(general.groups[index])
  end
  -- The view that the panel is turning into, and the next column to show it. One column turns in each frame, because a
  -- view changes as the user grabs a panel, when a long frame would show.
  local turning: { read to: content.View, column: number }? = nil
  local height = ui.store(content.height(general))
  local size = ui.store(themes:current().type.value.size)
  local lines = ui.store({ capture = '', keys = '', capturing = false } :: view.Status)
  local panel: uiHost.Panel? = nil
  local control: toggle.Toggle

  -- Whether the view is a manipulation's, whether a context changed since it was made, and how long the current
  -- manipulation has lasted.
  local manipulating, stale = false, false
  local lasted = 0
  local sinceStatus = INTERVAL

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

  local function turn(): ()
    local current = turning
    if current == nil then
      return
    end
    columns[current.column]:set(current.to.groups[current.column])
    detail:set(current.to.detail)
    current.column += 1
    if current.column > content.COLUMNS then
      turning = nil
    end
  end

  local function refreshView(dt: number): ()
    local certain = any(content.CERTAIN)
    lasted = if certain or any(content.PASSING) then lasted + dt else 0
    local wanted = lasted >= (if certain then GRABBED else PASSING)
    local current = listing
    if current and wanted == manipulating and not (wanted and stale) then
      return
    end
    if current == nil then
      current = service:list()
      listing = current
      general = content.general(current)
      height:set(content.height(general))
    end
    stale, manipulating = false, wanted
    turning = {
      to = if wanted then content.manipulation(current :: bindings.Listing, entered) else general,
      column = 1,
    }
  end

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
    group = 'Session',
    visible = settings.visible,
    show = function(_requested: boolean): ()
      refreshView(0)
      refreshStatus()
      local made = host:newPanel(context, {
        name = NAME,
        opens = { distance = settings.distance, drop = settings.drop },
        -- The mouse passes over it on the way to a window, and it takes no keys itself.
        passive = true,
      })
      ui.mount(
        made,
        view.Panel {
          detail = detail,
          columns = columns,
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
      control:set(not control:open())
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
    menu.capability,
    theme.capability,
    uiHost.capability,
    uiComponents.capability,
  },
  init = init,
}
