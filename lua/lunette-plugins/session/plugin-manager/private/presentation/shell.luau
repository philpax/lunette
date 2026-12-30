-- Owns the manager panel, its confirmation dialog, the wrist-menu action, and the refresh while the panel is shown.
-- The controller owns composition and draft decisions.

local plugin = require '@lunette-plugin'
local ui = require '@lunette-plugins/ui/react'
local uiHost = require '@lunette-contracts/ui-host'
local uiComponents = require '@lunette-contracts/ui-components'
local composition = require '@lunette-contracts/composition'
local frame = require '@lunette-contracts/frame'
local menu = require '@lunette-contracts/menu'
local toggle = require '@lunette-plugins/menu/toggle'
local focus = require '@lunette-contracts/focus'
local notifications = require '@lunette-contracts/notifications'
local config = require '../../config'
local controller = require '../composition/controller'
local brokers = require '../inspection/brokers'
local graphKinds = require './graph-kinds'
local model = require './model'
local graphView = require './graph-view'
local app = require './app'

local shell = {}

export type Services = {
  read composition: composition.Service,
  read frame: frame.Service,
  read menu: menu.Service,
  read host: uiHost.Service,
  read components: uiComponents.Service,
  read focus: focus.Service,
  -- Creates a panel owned by the manager.
  read open: (uiHost.PanelOptions) -> uiHost.Panel,
}

-- Width of the sidebar as a share of the panel, up to a maximum in metres.
local SIDEBAR_SHARE, SIDEBAR_MAXIMUM = 0.4, 0.42

-- Reports a failed action as a notification while a notifications provider is loaded. A child consumer keeps a
-- missing provider from disabling the manager.
local function notifier(context: plugin.Context): (string, string) -> ()
  local current = plugin.connectOptional(context, 'desktop/manager/notify', notifications.capability)
  return function(title: string, body: string): ()
    local connection = current()
    if connection then
      connection.service:notify(connection.owner, { title = title, body = body, level = 'error' })
    end
  end
end

function shell.start(context: plugin.Context, settings: config.Settings, services: Services): ()
  local state = controller.new(services.composition, brokers.watch(context))
  state.presentation = settings.view
  local notify = notifier(context)
  local kinds = graphKinds.register(services.host, context)
  local revision = ui.store(0)
  local dead = false
  local visible = false
  local untilRefresh = settings.refreshInterval
  local opener: toggle.Toggle? = nil
  local panel: uiHost.Panel? = nil
  local dialog: uiHost.Panel? = nil
  local canvas: uiHost.Ref = { current = nil }
  -- The session focus target a text field of the panel took, returned when the field's edit ends.
  local keyboard: focus.TargetHandle? = nil

  local renderedAppearance = services.host:defaultAppearance()
  local function render(): ()
    revision:set(revision:get() + 1)
  end
  local function closeDialog(): ()
    local open = dialog
    dialog = nil
    if open and not open.dead then
      open:destroy()
    end
  end
  local function run(id: string): ()
    local button = controller.button(state, id)
    local ok = controller.invoke(state, id)
    if not ok and button and button.reason == nil then
      notify(`{button.label} failed`, state.message)
    end
    render()
  end
  local function confirm(confirmation: controller.Confirmation): ()
    local parent = panel
    if not parent or parent.dead then
      return
    end
    closeDialog()
    local opened = services.open {
      name = 'desktop/manager/confirm',
      presentation = 'dialog',
      parent = parent,
      modality = 'panel',
    }
    dialog = opened
    opened.root:bind {
      render = function(): ()
        opened.root:submit(app.Confirm(services.components, {
          confirmation = confirmation,
          onConfirm = function(): ()
            closeDialog()
            controller.update(state)
            local selected = controller.selected(state)
            if selected and selected.id == confirmation.entry then
              run(confirmation.action)
            else
              state.message = 'The selection changed, so the action did not run.'
              render()
            end
          end,
          onCancel = closeDialog,
        }))
      end,
    }
  end
  local function releaseField(): ()
    local target = keyboard
    keyboard = nil
    if target and not target.dead and services.focus:focused() == target then
      target:blur()
    end
  end
  local function close(): ()
    local current = panel
    panel = nil
    visible = false
    closeDialog()
    releaseField()
    controller.graphCancel(state)
    controller.endSearch(state)
    controller.cancelText(state)
    if current then
      current:destroy()
    end
  end

  local value: model.Model = {
    state = state,
    revision = revision,
    change = function(change: () -> ()): ()
      change()
      render()
    end,
    invoke = function(id: string): ()
      local confirmation = controller.confirmation(state, id)
      if confirmation then
        confirm(confirmation)
      else
        run(id)
      end
    end,
    close = function(): ()
      if opener then
        opener:set(false)
      end
    end,
    kinds = kinds,
    sidebarWidth = math.min(SIDEBAR_MAXIMUM, settings.width * SIDEBAR_SHARE),
    canvas = canvas,
    focusField = function(node: uiHost.Node): ()
      if node:focus() then
        keyboard = services.focus:focused()
      end
    end,
    releaseField = releaseField,
    defaultAppearance = function(): boolean
      renderedAppearance = services.host:defaultAppearance()
      return renderedAppearance
    end,
    setDefaultAppearance = function(on: boolean): ()
      services.host:setDefaultAppearance(on)
    end,
  }
  context:effect(function(): () -> ()
    return function(): ()
      dead = true
      closeDialog()
    end
  end)
  -- Opening and closing saves `visible`, so the manager opens at the next start as it was left.
  opener = toggle.attach(context, services.menu, {
    id = 'desktop/manager/open',
    label = 'Plugins',
    group = 'System',
    visible = settings.visible,
    show = function(requested: boolean): ()
      local made = services.open {
        name = 'desktop/manager',
        persistenceKey = 'manager',
        openReason = if requested then 'explicit' else 'restore',
        pose = lovr.math.newMat4():translate(settings.position),
        width = settings.width,
        height = settings.height,
        grabbable = true,
      }
      panel, visible = made, true
      untilRefresh = settings.refreshInterval
      controller.update(state)
      ui.mount(made, app.Root(value), { components = services.components, owner = context })
    end,
    reopen = function(): boolean
      local current = panel
      if current and not current.dead and current.hidden then
        current:requestOpen()
        return true
      end
      return false
    end,
    hide = close,
  })
  services.frame:onUpdate(context, {
    phase = 'scene',
    run = function(dt: number): ()
      if dead or not visible or not panel or panel.dead then
        return
      end
      -- The canvas has its size after layout, and the camera fits the graph once it has one.
      local node = canvas.current
      if node and not node.dead and state.presentation == 'graph' then
        local scale = graphView.PIXEL
        if controller.resize(state, node.bounds.width / scale, node.bounds.height / scale) then
          render()
        end
      end
      untilRefresh -= dt
      if untilRefresh <= 0 then
        untilRefresh = settings.refreshInterval
        local changed = controller.update(state)
        if changed or services.host:defaultAppearance() ~= renderedAppearance then
          render()
        end
      end
    end,
  })
end

return shell
