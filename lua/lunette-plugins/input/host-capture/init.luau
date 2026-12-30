-- Presents host input capture in VR as a consumer of the native capture API: a wrist menu action that toggles capture
-- and shows its state, which the gauntlet shows through the action's shortcut, and a notification for each change. The
-- native layer owns capture, its chord, and every release, so this plugin holds no capture state and never ends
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

-- Seconds a start waits before a notification says what for. Most starts take effect at once, and their start
-- notification says enough.
local PENDING_NOTICE = 1

local action = plugin.consumer<<Empty, Empty>>({
  name = 'desktop/capture/menu',
  requires = { menu.capability },
  init = function(context: plugin.Context, _settings: Empty): ()
    local menuService: menu.Service = context:require(menu.capability)
    local shown = presentation.action(lunette.inputCapture())
    local registration = menuService:register(context, {
      id = presentation.ACTION_ID,
      label = presentation.LABEL,
      group = menu.TOP,
      order = 2,
      icon = shown.icon,
      selected = shown.selected,
      run = function(): ()
        if not context:active() then
          return
        end
        -- The native state decides, because the chord and the automatic releases change it without this plugin.
        if lunette.inputCapture().state == 'inactive' then
          lunette.startInputCapture()
        else
          lunette.stopInputCapture()
        end
      end,
    })
    context:on {
      event = lunette.onInputCaptureChanged,
      run = function(_event: lunette.InputCaptureChangedEvent): ()
        if context:active() then
          registration:update(presentation.action(lunette.inputCapture()))
        end
      end,
    }
  end,
}).definition

local notices = plugin.consumer<<Empty, Empty>>({
  name = 'desktop/capture/notifications',
  requires = { notifications.capability, frame.capability },
  init = function(context: plugin.Context, _settings: Empty): ()
    local service: notifications.Service = context:require(notifications.capability)
    local frameService: frame.Service = context:require(frame.capability)
    -- The bindings service names the capture chord's input as the bindings reference does.
    local inspected = plugin.connectOptional(context, 'desktop/capture/notifications/bindings', bindings.capability)

    local function chord(): string?
      local connection = inspected()
      if connection then
        for _, listed in connection.service:list().bindings do
          if listed.entry == 'native/capture' and listed.keyboardMouse then
            return listed.keyboardMouse.label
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

    local active = lunette.inputCapture().state == 'active'
    -- The notice of what a start waits for, and how long it has waited, until the notice posts or the wait ends.
    local waiting: { read notice: notifications.Notification, elapsed: number }? = nil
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
        waiting = nil
        if event.change == 'pending' then
          local reason = event.reason
          local notice = if reason then presentation.WAITING[reason] else nil
          if notice and reason == 'barrier' then
            -- Only the user can go on from here, so the notice does not wait.
            post(notice)
          elseif notice then
            waiting = { notice = notice, elapsed = 0 }
          end
          return
        end
        local notification = presentation.notice(event, {
          status = lunette.inputCapture(),
          active = active,
          chord = if event.change == 'started' then chord() else nil,
        })
        active = event.change == 'started'
        if notification then
          post(notification)
        end
      end,
    }
    frameService:onUpdate(context, {
      phase = 'overlay',
      run = function(dt: number): ()
        local current = waiting
        if current then
          current.elapsed += dt
          if current.elapsed >= PENDING_NOTICE then
            waiting = nil
            post(current.notice)
          end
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
