-- Gives each window or monitor a titlebar: an attached toolkit panel with a joined outline. The titlebar scales with
-- its panel, moves it when grabbed, and offers selection, close, monitor actions, and the panel's context menu. The menu
-- control opens the context menu for every input method, and the context menu binding opens it from the mouse.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local focusContract = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'
local menuContract = require '@lunette-contracts/menu'
local notifications = require '@lunette-contracts/notifications'
local panels = require '@lunette-contracts/panels'
local uiHost = require '@lunette-contracts/ui-host'
local uiComponents = require '@lunette-contracts/ui-components'
local vocabulary = require '@lunette-contracts/vocabulary'
local ui = require '@lunette-plugins/ui/react'
local registrations = require '@lunette-plugins/input/binding-registrations'
local closing = require '@self/private/closing'
local config = require '@self/config'
local band = require '@self/private/band'
local controls = require '@self/private/controls'

export type Config = config.Config
export type Settings = config.Settings

-- The binding takes the secondary button without a modifier, so a modifier drag on the titlebar stays another
-- binding's, such as direct grab's rotate drag. AltGr counts as a modifier here, because a layout's third level is a
-- chord the user is typing rather than a click.
local MODIFIER_KEYS: { KeyCode } = { 'lctrl', 'rctrl', 'lalt', 'ralt', 'lshift', 'rshift', 'lgui', 'rgui' }

local SPECS: { bindings.Spec } = {
  {
    name = 'context-menu',
    title = "Open the panel's menu",
    description = "Opens the panel's context menu.",
    context = 'always',
    subject = 'panel',
    keyboardMouse = {
      label = 'Secondary button on a titlebar',
      -- The press opens the menu, as a desktop titlebar's does, so the binding takes every gesture that the press
      -- begins.
      inputs = {
        {
          kind = 'mouse',
          controls = { 'secondary' },
          gestures = { 'tap', 'hold', 'drag', 'double-tap' },
          surfaces = { 'titlebar' },
        },
      },
    },
  },
}

local function closeSpec(run: () -> (), offered: () -> boolean): bindings.Spec
  return {
    name = 'close',
    title = 'Close',
    description = 'Closes the panel under the cursor as its close button does, or the panel that has the keys while the '
      .. 'cursor is on none.',
    context = 'always',
    subject = 'panel',
    keyboardMouse = {
      label = 'Super+Q over a panel',
      inputs = { { kind = 'key', controls = { 'q' }, modifiers = { 'lunette' } } },
    },
    run = function(_press: bindings.Press): ()
      run()
    end,
    offered = offered,
  }
end

type TitlebarProps = { options: ui.Store<controls.Options>, menu: ui.WritableStore<boolean> }

local Titlebar = ui.component('Titlebar', function(props: TitlebarProps): ui.Child
  local c = ui.useComponents()
  local options = ui.useStore(props.options)
  local menuOpen = ui.useStore(props.menu)
  local buttons: { ui.Child } = {}
  for _, action in options.actions do
    buttons[#buttons + 1] = c.Button {
      key = action.id,
      label = action.label,
      variant = 'band',
      disabledReason = if action.enabled then nil else 'Waiting for the portal to answer.',
      onActivate = action.run,
    }
  end
  return c.Panel {
    title = options.title,
    onClose = options.close,
    properties = options.properties,
    propertiesControl = options.properties ~= nil,
    -- The titlebar also opens the menu from the mouse, so it holds whether the menu is open.
    menuOpen = menuOpen,
    onMenuOpenChange = function(open: boolean)
      props.menu:set(open)
    end,
    c.HeaderActions { buttons },
  }
end)

type Entry = {
  panel: uiHost.Panel,
  options: ui.WritableStore<controls.Options>,
  menu: ui.WritableStore<boolean>,
  attachment: vocabulary.FrameAttachment?,
  -- The scale that the titlebar and its outline were last given.
  scale: number,
}

-- The outline that goes around a panel and its titlebar at a scale.
local function outline(theme: uiHost.Theme, height: number, scale: number): vocabulary.FrameStyle
  return {
    headerHeight = height * scale,
    headerGap = theme.spacing.sm * scale,
    headerRadius = theme.radii.panel * scale,
    borderThickness = theme.sizes.headerRule * scale,
    borderDepth = theme.elevation.panelDepth,
    borderColor = table.clone(theme.colors.header),
  }
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/decorations',
  requires = { frame.capability, panels.capability, uiHost.capability, uiComponents.capability },
  schema = config.schema,
  init = function(context: plugin.Context, settings: Settings): ()
    local frames = context:require(frame.capability)
    local registry = context:require(panels.capability)
    local host = context:require(uiHost.capability)
    local components = context:require(uiComponents.capability)
    local notified = plugin.connectOptional(context, 'desktop/decorations/notifications', notifications.capability)
    local waiting: closing.Waiting = {}
    -- Watches a window that was asked to close. A mirror stops at once.
    local function asked(target: panels.Panel): ()
      if target.kind == 'window' then
        closing.asked(waiting, target.source, lunette.windows())
      end
    end
    local entries: { [panels.Panel]: Entry } = {}
    local refusal: string? = nil
    local function remove(target: panels.Panel): ()
      local entry = entries[target]
      if entry then
        entries[target] = nil
        if entry.attachment then
          entry.attachment:dispose()
        end
        entry.panel:destroy()
      end
    end
    local refresh: () -> ()
    refresh = function(): ()
      local theme = host:theme()
      local height = settings.height or theme.sizes.header
      local live: { [panels.Panel]: boolean } = {}
      local ended: { panels.Panel } = {}
      for _, target in registry:all() do
        if target.dead or target.source.dead then
          continue
        end
        live[target] = true
        local scale = band.scale(target:magnification(), theme)
        local entry = entries[target]
        local options = if entry and controls.current(entry.options:get(), target)
          then nil
          else controls.options(context, target, refusal, function(): ()
            if context:active() and not target.dead and not target.source.dead then
              local accepted, reason = lunette.selectMonitors()
              refusal = if accepted then nil else reason
              refresh()
            end
          end, function(): ()
            asked(target)
          end)
        if entry then
          if options and not controls.sameContent(entry.options:get(), options) then
            entry.options:set(options)
          end
        elseif options then
          local store = ui.store(options)
          local menu = ui.store(false)
          local surface = (target :: any) :: vocabulary.Surface
          local panel = host:newPanel(context, {
            name = `desktop/decorations/{target.kind}/{target.source.id}`,
            presentation = 'attach',
            openReason = 'restore',
            target = surface,
            height = height,
          })
          panel:setScale(scale)
          -- The outline joins the titlebar where the panel service can draw it, around a flat panel.
          local attachment = if target.attachFrame
            then target:attachFrame(context, outline(theme, height, scale))
            else nil
          ui.mount(panel, Titlebar { options = store, menu = menu }, { components = components, owner = context })
          entries[target] = { panel = panel, options = store, menu = menu, attachment = attachment, scale = scale }
        end
        local current = entries[target]
        if current.scale ~= scale then
          current.scale = scale
          current.panel:setScale(scale)
          if current.attachment then
            current.attachment:update(outline(theme, height, scale))
          end
        end
        -- The titlebar follows its target's curve and axis without committing, so the bar and the panel wrap
        -- together. Its own curve is in the metres of its layout.
        current.panel:setCurve(target.curve * scale, target.curveAxis, false)
        -- A titlebar outside a joined outline leaves a small gap below its panel.
        local joined = current.attachment ~= nil and current.attachment:isJoined()
        current.panel:setGap(if joined then 0 else theme.spacing.sm * scale)
      end
      for target in entries do
        if not live[target] then
          ended[#ended + 1] = target
        end
      end
      for _, target in ended do
        remove(target)
      end
    end
    -- A removed panel's titlebar ends at once, so it is never offered after its panel.
    registry:onRemoved(context, {
      run = function(target: panels.Panel): ()
        remove(target)
      end,
    })
    -- The context menu binding: a mouse's secondary press on a titlebar opens its panel's context menu.
    local bound = registrations.connect(context, 'desktop/decorations/bindings', SPECS)
    local function modified(): boolean
      for _, key in MODIFIER_KEYS do
        if frames:isKeyDown(key) then
          return true
        end
      end
      return false
    end
    local function openMenu(surface: vocabulary.Surface): boolean
      for _, entry in entries do
        if not entry.panel.dead and entry.panel:surface() == surface then
          entry.menu:set(true)
          return true
        end
      end
      return false
    end
    context:child(plugin.consumer<<{}, {}>>({
      name = 'desktop/decorations/close',
      requires = { focusContract.capability, interaction.capability },
      init = function(child: plugin.Context, _settings: {}): ()
        local service: interaction.Service = child:require(interaction.capability)
        local focus: focusContract.Service = child:require(focusContract.capability)
        -- The panel that has the keys: a toolkit panel, or the panel of the window whose sink has them.
        local function focused(): vocabulary.Surface?
          local sink = focus:focusedSink()
          if not sink then
            return focus:focusedSurface()
          end
          for _, panel in registry:all() do
            if panel.kind == 'window' and panel.source.sink == sink then
              return panel
            end
          end
          return nil
        end
        local function closing(): vocabulary.Surface?
          local under = service:under 'mouse'
          return if under then under.panel else focused()
        end
        registrations.connect(child, 'desktop/decorations/close/bindings', {
          closeSpec(function(): ()
            local target = closing()
            local requestClose = if target and not target.dead then target.requestClose else nil
            if target and requestClose and requestClose(target) then
              for _, panel in registry:all() do
                if (panel :: any) == target then
                  asked(panel)
                end
              end
            end
          end, function(): boolean
            -- Over empty space the binding closes the focused panel, which a list cannot tell the user in a word.
            local under = service:under 'mouse'
            return under ~= nil and not under.panel.dead and under.panel.requestClose ~= nil
          end),
        })
      end,
    }).definition)
    -- The binding runs only while a menu provider runs, so a press opens a menu that a provider lists, and without one
    -- the press reaches the titlebar as any other press does.
    context:child(plugin.consumer<<{}, {}>>({
      name = 'desktop/decorations/context-menu',
      requires = { interaction.capability, menuContract.capability },
      init = function(child: plugin.Context, _settings: {}): ()
        local service: interaction.Service = child:require(interaction.capability)
        service:onEdge(child, {
          run = function(pointer: interaction.Pointer, _input: interaction.Input, edge: interaction.Edge): ()
            if
              pointer.kind == 'mouse'
              and edge.secondary
              and pointer.session == nil
              and not modified()
              and bound:applies('context-menu', 'keyboardMouse')
              and openMenu(edge.surface)
            then
              edge.consume()
            end
          end,
        })
      end,
    }).definition)
    refresh()
    frames:onUpdate(context, {
      phase = 'scene',
      order = -300,
      run = function(dt: number): ()
        refresh()
        if next(waiting) == nil then
          return
        end
        for _, ignored in closing.ignored(waiting, lunette.windows(), dt) do
          local connection = notified()
          if connection then
            local title, body = closing.message(ignored)
            connection.service:notify(connection.owner, { title = title, body = body, level = 'warning' })
          end
        end
      end,
    })
  end,
}
