-- Boots the capture plugin in VR with the notifications provider, the bindings service that names the capture toggle,
-- and, when asked, the wrist menu at its default configuration.
local testing = require '@testing'
local notifications = require '@lunette-contracts/notifications'
local vrUi = require '@testing/vr-ui'
local uiPanels = require '@testing/ui-panels'
local wristMenu = require '@testing/wrist-menu'

local environment = {}

export type Environment = {
  running: vrUi.Fixture,
  native: testing.Native,
  panels: uiPanels.Recorder,
  notifications: notifications.Service,
}

export type Options = {
  -- Starts the wrist menu on the left wrist, facing the head.
  read wrist: boolean?,
  -- Changes the fake before the plugins start.
  read setup: ((testing.Native) -> ())?,
}

function environment.boot(options: Options?): Environment
  local given: Options = options or {}
  local native = testing.native()
  if given.setup then
    given.setup(native)
  end
  local panels = uiPanels.new()
  local entries: { testing.ComposeEntry | string } = {
    'frame',
    'surfaces',
    'drops',
    'focus',
    'bindings',
    'interaction',
    'desktop/grab',
    'theme',
    'laser',
    'desktop/pointing',
    panels.entry,
    'ui-standard',
    'menu',
    'notifications',
  }
  if given.wrist then
    table.insert(entries, 'desktop/menu')
  end
  table.insert(entries, 'desktop/capture')
  local running = vrUi.boot(entries, { native = native })
  if given.wrist then
    running:pose('left', wristMenu.facingPose())
    running:tracked('left', true)
  end
  running:step()
  local session = assert(running.session)
  return {
    running = running,
    native = native,
    panels = panels,
    notifications = assert(session:observe(notifications.capability).service),
  }
end

-- The capture notifications in the history, oldest first.
function environment.history(env: Environment): { notifications.Notification }
  local result: { notifications.Notification } = {}
  for _, entry in env.notifications.history:get() do
    table.insert(result, entry.notification)
  end
  return result
end

-- The newest notification in the history.
function environment.latest(env: Environment): notifications.Notification
  local history = env.notifications.history:get()
  return assert(history[#history], 'a notification was posted').notification
end

-- The titles of the toasts that show now.
function environment.toasts(env: Environment): string
  local titles: { string } = {}
  for _, registration in env.notifications:inspect().registrations do
    table.insert(titles, registration.name or '?')
  end
  return table.concat(titles, ',')
end

return environment
