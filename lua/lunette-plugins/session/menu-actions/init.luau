-- Retains Reload during keyboard and panel outages, and scopes Keyboard and Hide panels to the services they drive.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local menu = require '@lunette-contracts/menu'
local display = require '@lunette-contracts/keyboard-display'
local panels = require '@lunette-contracts/panels'
local frame = require '@lunette-contracts/frame'
local uiHost = require '@lunette-contracts/ui-host'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local schema = require '@lunette-plugin/schema'
local laser = require '@lunette-contracts/laser'
local registrations = require '@lunette-plugins/input/binding-registrations'

local config = require '@self/config'
local doubleTap = require '@self/private/double-tap'

export type Config = config.Config
export type Settings = config.Settings

-- The keyboard toggle has no settings.
type Empty = {}

-- Hide panels starts in the saved state and reports changes to its parent, which owns the saved setting.
local function forget(_hidden: boolean): () end
local PANELS_SCHEMA = schema.object {
  hidden = schema.default(schema.boolean())(false),
  remember = schema.default(schema.callback(forget))(forget),
}
type PanelsConfig = schema.Input<typeof(PANELS_SCHEMA)>
type PanelsSettings = schema.Output<typeof(PANELS_SCHEMA)>

-- A keyboard, drawn white so that a renderer's tint gives it its ink.
local KEYBOARD_ICON =
  [[<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="5" width="20" height="14" rx="2"/><path d="M6 9h.01M10 9h.01M14 9h.01M18 9h.01M6 12h.01M10 12h.01M14 12h.01M18 12h.01M8 15.5h8"/></svg>]]

local keyboard = plugin.consumer<<Empty, Empty>>({
  name = 'desktop/actions/keyboard',
  requires = { menu.capability, display.capability },
  init = function(context: plugin.Context, _settings: Empty): ()
    local menuService: menu.Service = context:require(menu.capability)
    local displayService: display.Service = context:require(display.capability)
    local toggle = menuService:register(context, {
      id = 'desktop/keyboard/toggle',
      label = 'Keyboard',
      group = menu.TOP,
      order = 3,
      icon = KEYBOARD_ICON,
      selected = displayService:isVisible(),
      run = function(): ()
        if context:active() then
          displayService:toggle()
        end
      end,
    })
    displayService:onChanged(context, {
      run = function(change: display.Change): ()
        if context:active() then
          toggle:update { selected = change.visible }
        end
      end,
    })
  end,
}).definition

-- Two overlapping panels while they show, and the same with a slash through them while they are hidden. They are
-- drawn white so that a renderer's tint gives them its ink.
local SHOWN_ICON =
  [[<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="7" width="13" height="11" rx="2"/><path d="M8 4h11a2 2 0 0 1 2 2v9"/></svg>]]
local HIDDEN_ICON =
  [[<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="7" width="13" height="11" rx="2" opacity="0.5"/><path d="M8 4h11a2 2 0 0 1 2 2v9" opacity="0.5"/><path d="M3 3l18 18"/></svg>]]

-- Hides every window and monitor panel, every toolkit panel but the essential ones such as the wrist menu, and the
-- keyboard, including panels that open while they are hidden, until it is chosen again. The menu action and a double
-- tap of the left controller's upper face button both choose it. The overrides are this activation's own, so a panel
-- another plugin hides stays hidden when they are shown, and the keyboard returns where it was, if it was up. The
-- toolkit and the keyboard are optional, so their outages leave the window panels' toggle working.
local panelVisibility = plugin.consumer<<PanelsConfig, PanelsSettings>>({
  name = 'desktop/actions/panels',
  schema = PANELS_SCHEMA,
  requires = { menu.capability, panels.capability, frame.capability },
  init = function(context: plugin.Context, settings: PanelsSettings): ()
    local menuService: menu.Service = context:require(menu.capability)
    local panelService: panels.Service = context:require(panels.capability)
    local frameService: frame.Service = context:require(frame.capability)
    local toolkit = plugin.connectOptional(context, 'desktop/actions/panels/toolkit', uiHost.capability)
    local keyboard = plugin.connectOptional(context, 'desktop/actions/panels/keyboard', display.capability)
    local overrides: { plugin.Effect } = {}
    local hidden = false
    local function hide(panel: panels.Panel): ()
      if not panel.dead then
        table.insert(overrides, panel:setHidden(context, true))
      end
    end
    local toggle: menu.Registration
    local function setHidden(value: boolean): ()
      hidden = value
      if hidden then
        for _, panel in panelService:all() do
          hide(panel)
        end
        local host = toolkit()
        if host then
          table.insert(overrides, host.service:hidePanels(host.owner))
        end
        local board = keyboard()
        if board then
          table.insert(overrides, board.service:suppress(board.owner))
        end
      else
        for _, override in overrides do
          override:dispose()
        end
        table.clear(overrides)
      end
      toggle:update { selected = hidden, icon = if hidden then HIDDEN_ICON else SHOWN_ICON }
    end
    local function choose(): ()
      if context:active() then
        setHidden(not hidden)
        settings.remember(hidden)
      end
    end
    toggle = menuService:register(context, {
      id = 'desktop/panels/hide',
      label = 'Hide panels',
      group = menu.TOP,
      order = 4,
      icon = SHOWN_ICON,
      selected = false,
      run = choose,
    })
    if settings.hidden then
      setHidden(true)
    end
    -- The laser maps the face-button roles to the controller's buttons.
    local laserService = plugin.connectOptional(context, 'desktop/actions/panels/laser', laser.capability)
    local bound = registrations.connect(context, 'desktop/actions/panels/bindings', {
      {
        name = 'hide-panels',
        title = 'Hide or show every panel',
        description = 'Hides every panel, or shows them again.',
        context = 'always',
        controllers = {
          label = "Double-tap the left hand's upper face button",
          inputs = {
            { kind = 'controller', controls = { 'upper-face' }, hands = { 'left' }, gestures = { 'double-tap' } },
          },
        },
      },
    })
    local taps = doubleTap.new()
    frameService:onUpdate(context, {
      phase = 'input',
      run = function(dt: number): ()
        local connection = laserService()
        local down = connection ~= nil and connection.service:faceButton('left', 'upper')
        -- While a more specific binding shadows the double-tap, such as the increment hold during a controller grab,
        -- its taps do not count, so a tap during the grab never pairs with one after it.
        if not bound:applies('hide-panels', 'controllers') then
          doubleTap.reset(taps, down)
        elseif doubleTap.step(taps, down, dt) then
          choose()
        end
      end,
    })
    panelService:onAdded(context, {
      run = function(panel: panels.Panel): ()
        if hidden and context:active() then
          hide(panel)
        end
      end,
    })
  end,
}).definition

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/actions',
  schema = config.schema,
  requires = { menu.capability },
  init = function(context: plugin.Context, settings: Settings): ()
    local menuService: menu.Service = context:require(menu.capability)
    menuService:register(context, {
      id = 'desktop/reload',
      label = 'Reload configuration',
      group = 'System',
      run = function(): ()
        if not context:active() then
          return
        end
        local reloaded, message = lunette.reload()
        if not reloaded then
          logging.report('configuration was not reloaded: ' .. tostring(message), 'error')
        end
      end,
    })
    context:child(keyboard)
    context:child(panelVisibility, {
      hidden = settings.panelsHidden,
      remember = function(hidden: boolean): ()
        if context:active() then
          context:save { panelsHidden = hidden }
        end
      end,
    })
  end,
}
