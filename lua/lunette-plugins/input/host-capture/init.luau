-- Presents host input capture in VR as a consumer of the native capture API: a wrist menu action that toggles capture
-- and shows its state, which the gauntlet shows through the action's shortcut, and a notification for each change. The
-- native layer owns capture, its toggle, and every release, so this plugin holds no capture state and never ends
-- capture when it stops. The action and the notifications are separate children, so an outage of the menu or the
-- notifications leaves the other working.
-- docs/development/native/host-desktop.md#input-capture owns the native semantics.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local menu = require '@lunette-contracts/menu'
local notifications = require '@lunette-contracts/notifications'
local frame = require '@lunette-contracts/frame'
local bindings = require '@lunette-contracts/bindings'

local presentation = require '@self/private/presentation'

-- The plugin has no settings.
type Empty = {}

-- Seconds between reads of the capture status while the native layer opens its sources, which no change reports.
local OPENING_POLL = 0.5
-- Seconds a start waits for held keys and buttons before a notification says so. Most starts take effect at once, and
-- their start notification says enough.
local PENDING_NOTICE = 1

local action = plugin.consumer<<Empty, Empty>>({
  name = 'desktop/capture/menu',
  requires = { menu.capability, frame.capability },
  init = function(context: plugin.Context, _settings: Empty): ()
    local menuService: menu.Service = context:require(menu.capability)
    local frameService: frame.Service = context:require(frame.capability)
    local status = lunette.inputCapture()
    local shown = presentation.action(status)
    local registration = menuService:register(context, {
      id = presentation.ACTION_ID,
      label = presentation.LABEL,
      group = 'Session',
      icon = shown.icon,
      selected = shown.selected,
      disabledReason = if shown.disabledReason then shown.disabledReason else nil,
      run = function(): ()
        if not context:active() then
          return
        end
        -- The native state decides, because the toggle and the automatic releases change it without this plugin.
        if lunette.inputCapture().state == 'inactive' then
          lunette.startInputCapture()
        else
          lunette.stopInputCapture()
        end
      end,
    })
    local opening = presentation.opening(status)
    local function refresh(): ()
      local current = lunette.inputCapture()
      opening = presentation.opening(current)
      registration:update(presentation.action(current))
    end
    context:on {
      event = lunette.onInputCaptureChanged,
      run = function(_event: lunette.InputCaptureChangedEvent): ()
        if context:active() then
          refresh()
        end
      end,
    }
    local since = 0
    frameService:onUpdate(context, {
      phase = 'input',
      run = function(dt: number): ()
        if not opening then
          return
        end
        since += dt
        if since >= OPENING_POLL then
          since = 0
          refresh()
        end
      end,
    })
  end,
}).definition

local notices = plugin.consumer<<Empty, Empty>>({
  name = 'desktop/capture/notifications',
  requires = { notifications.capability, frame.capability },
  init = function(context: plugin.Context, _settings: Empty): ()
    local service: notifications.Service = context:require(notifications.capability)
    local frameService: frame.Service = context:require(frame.capability)
    -- The bindings service names the capture toggle's input as the bindings reference does.
    local inspected = plugin.connectOptional(context, 'desktop/capture/notifications/bindings', bindings.capability)

    -- The capture toggle's input, while configuration enables the toggle and a bindings service describes it.
    local function toggleInput(): string?
      local connection = inspected()
      if not connection then
        return nil
      end
      for _, binding in lunette.nativeBindings() do
        if binding.entry == 'native/capture' and binding.enabled and binding.keyboard then
          for _, listed in connection.service:list().bindings do
            if listed.id == binding.id and listed.keyboardMouse then
              return listed.keyboardMouse.label
            end
          end
        end
      end
      return nil
    end

    -- Only the latest capture notification shows as a toast; the history keeps every one.
    local current: notifications.Handle? = nil
    local function post(notification: notifications.Notification): ()
      local previous = current
      if previous and not previous.dead then
        previous:dismiss()
      end
      current = service:notify(context, notification)
    end

    local waiting: number? = nil
    context:on {
      event = lunette.onInputCaptureChanged,
      run = function(event: lunette.InputCaptureChangedEvent): ()
        if not context:active() then
          return
        end
        -- A request that changed nothing leaves the wait and the notifications as they are.
        if event.change == 'unchanged' then
          return
        end
        if event.change == 'pending' then
          waiting = 0
          return
        end
        waiting = nil
        local notification =
          presentation.notice(event, lunette.inputCapture(), if event.change == 'started' then toggleInput() else nil)
        if notification then
          post(notification)
        end
      end,
    }
    frameService:onUpdate(context, {
      phase = 'overlay',
      run = function(dt: number): ()
        local elapsed = waiting
        if elapsed == nil then
          return
        end
        elapsed += dt
        if elapsed < PENDING_NOTICE then
          waiting = elapsed
          return
        end
        waiting = nil
        if lunette.inputCapture().state == 'pending' then
          post(presentation.PENDING)
        end
      end,
    })
  end,
}).definition

return plugin.consumer<<Empty, Empty>> {
  name = 'desktop/capture',
  init = function(context: plugin.Context, _settings: Empty): ()
    context:child(action)
    context:child(notices)
  end,
}
