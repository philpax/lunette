-- Offers the host's desktop applications in a submenu of the menu. The first window of a launched application takes the
-- place of the menu that it was chosen from. See README.md.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local frame = require '@lunette-contracts/frame'
local menu = require '@lunette-contracts/menu'
local notifications = require '@lunette-contracts/notifications'
local rules = require '@lunette-contracts/rules'
local vocabulary = require '@lunette-contracts/vocabulary'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local catalog = require '@self/private/catalog'
local launches = require '@self/private/launches'
local config = require '@self/config'

export type Config = config.Config
export type Settings = config.Settings

local NAME = 'desktop/launcher'
-- A launch takes the place of the menu, whatever the arrangement, the saved poses, or the configuration say.
local PRECEDENCE = vocabulary.PRECEDENCE.native + 100
-- Seconds between looks for applications while none are listed, as before the first scan finishes.
local RETRY = 1
local NONE_FOUND = 'No applications were found.'

local function init(context: plugin.Context, settings: Settings): ()
  local menus: menu.Service = context:require(menu.capability)
  local ruleService: rules.Service = context:require(rules.capability)
  local frames: frame.Service = context:require(frame.capability)
  local notified = plugin.connectOptional(context, NAME .. '/notifications', notifications.capability)
  local pending: launches.Launches = {}

  local function warn(title: string, body: string?): ()
    local connection = notified()
    if connection then
      connection.service:notify(connection.owner, { title = title, body = body, level = 'warning' })
    else
      logging.report(`{title}: {body or 'no reason was given'}`, 'warn')
    end
  end

  local function launch(application: lunette.Application, origin: menu.Origin): ()
    local command = catalog.command(application, lunette.applications(), settings.terminal)
    if not command then
      warn(`Could not start {application.name}`, 'It runs in a terminal, and no terminal emulator was found.')
      return
    end
    local process = lunette.spawn { argv = command, cwd = application.directory }
    launches.add(pending, process.id, application.name, origin.pose)
    origin.close()
  end

  local function items(): { menu.Item }
    local result: { menu.Item } = {}
    for _, application in lunette.applications() do
      result[#result + 1] = {
        id = application.id,
        label = application.name,
        group = catalog.category(application.categories),
        run = function(origin: menu.Origin): ()
          launch(application, origin)
        end,
      }
    end
    return result
  end

  local found = #lunette.applications() > 0
  local registration = menus:register(context, {
    id = NAME,
    label = 'Applications',
    group = 'Session',
    disabledReason = if found then nil else NONE_FOUND,
    submenu = items,
  })

  ruleService:addSource(context, {
    name = NAME,
    precedence = PRECEDENCE,
    resolve = function(window: lunette.Window): rules.Properties?
      local process = window.process
      local pose = if process then launches.claim(pending, process.id, window.id) else nil
      return if pose then { pose = pose } else nil
    end,
  })

  context:on {
    event = lunette.onProcessExited,
    run = function(event: lunette.ProcessExitedEvent): ()
      local launched = launches.forget(pending, event.process.id)
      if launched and event.outcome == 'spawnFailed' then
        warn(`Could not start {launched.name}`, event.message)
      end
    end,
  }

  local waited = 0
  frames:onUpdate(context, {
    phase = 'scene',
    run = function(dt: number): ()
      launches.age(pending, dt)
      if found then
        return
      end
      waited += dt
      if waited >= RETRY then
        waited = 0
        if #lunette.applications() > 0 then
          found = true
          registration:update { disabledReason = false }
        end
      end
    end,
  })
end

return plugin.consumer<<Config, Settings>> {
  name = NAME,
  schema = config.schema,
  requires = { frame.capability, menu.capability, rules.capability },
  init = init,
}
