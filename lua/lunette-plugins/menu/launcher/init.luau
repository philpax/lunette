-- Offers the host's desktop applications in a submenu of the menu. The first window of a launched application takes the
-- place of the menu that it was chosen from. See README.md.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local applications = require '@lunette-contracts/applications'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'
local menu = require '@lunette-contracts/menu'
local notifications = require '@lunette-contracts/notifications'
local placement = require '@lunette-contracts/placement'
local rules = require '@lunette-contracts/rules'
local surfaces = require '@lunette-contracts/surfaces'
local uiComponents = require '@lunette-contracts/ui-components'
local uiHost = require '@lunette-contracts/ui-host'
local vocabulary = require '@lunette-contracts/vocabulary'
local workspaces = require '@lunette-contracts/workspaces'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local catalog = require '@self/private/catalog'
local launches = require '@self/private/launches'
local panel = require '@self/private/panel'
local config = require '@self/config'

export type Config = config.Config
export type Settings = config.Settings

local NAME = 'desktop/launcher'
-- A launch takes the place of the menu, whatever the arrangement, the saved poses, or the configuration say.
local PRECEDENCE = vocabulary.PRECEDENCE.native + 100
local NONE_FOUND = 'No applications were found.'
local HANDED_OVER = 'It may already be open on the host desktop.'
local IN_LOG = "What it printed is in lunette's log."

local function init(context: plugin.Context, settings: Settings): ()
  local menus: menu.Service = context:require(menu.capability)
  local ruleService: rules.Service = context:require(rules.capability)
  local frames: frame.Service = context:require(frame.capability)
  local installed: applications.Service = context:require(applications.capability)
  local notified = plugin.connectOptional(context, NAME .. '/notifications', notifications.capability)
  local pending: launches.Launches = {}
  local ended: { launches.Ended } = {}
  local holdWorkspace: (() -> placement.LaunchHandoff)?

  local function warn(title: string, body: string?): ()
    local connection = notified()
    if connection then
      connection.service:notify(connection.owner, { title = title, body = body, level = 'warning' })
    else
      logging.report(`{title}: {body or 'no reason was given'}`, 'warn')
    end
  end

  -- `pose` is where the first window opens, or nil where the ordinary rules place it.
  local function launch(application: applications.Application, pose: Mat4?): boolean
    local command = catalog.command(application, installed:list(), settings.terminal)
    if not command then
      warn(`Could not start {application.name}`, 'It runs in a terminal, and no terminal emulator was found.')
      return false
    end
    local hold = holdWorkspace
    local handoff = if hold then hold() else nil
    -- The session's own directory is wherever the user started lunette, which means nothing to an application.
    local directory = application.directory or lovr.filesystem.getUserDirectory()
    local options: lunette.SpawnOptions = { argv = command, cwd = directory }
    local ok, process = pcall(lunette.spawn, options)
    if not ok then
      if handoff then
        handoff.hold:dispose()
      end
      error(process, 0)
    end
    local program = string.match(application.argv[1] or '', '[^/]*$') or ''
    launches.add(pending, process.id, {
      name = application.name,
      ids = { string.lower(application.id), string.lower(program) },
      pose = pose,
      handoff = handoff,
    })
    return true
  end

  local function openTerminal(pose: Mat4?): ()
    local terminal = catalog.terminal(installed:list(), settings.terminal)
    if terminal then
      launch(terminal, pose)
    else
      warn('Could not open a terminal', 'No terminal emulator was found.')
    end
  end

  local function items(): { menu.Item }
    local result: { menu.Item } = {}
    for _, application in installed:list() do
      result[#result + 1] = {
        id = application.id,
        label = application.name,
        group = catalog.category(application.categories),
        run = function(origin: menu.Origin): ()
          if launch(application, origin.pose) then
            origin.close()
          end
        end,
      }
    end
    -- What was installed since then shows the next time.
    installed:refresh()
    return result
  end

  local function reason(): string?
    return if #installed:list() > 0 then nil else NONE_FOUND
  end
  local registration = menus:register(context, {
    id = NAME,
    label = 'Applications',
    group = menu.TOP,
    order = 1,
    disabledReason = reason(),
    submenu = items,
  })

  -- The panel needs the toolkit, without which the menu still lists the applications for another presenter.
  context:child(plugin.consumer<<{}, {}>>({
    name = NAME .. '/panel',
    requires = {
      frame.capability,
      interaction.capability,
      menu.capability,
      surfaces.capability,
      uiHost.capability,
      uiComponents.capability,
    },
    init = function(child: plugin.Context, _settings: {}): ()
      panel.attach(child, NAME, openTerminal)
    end,
  }).definition)

  context:child(plugin.consumer<<{}, {}>>({
    name = NAME .. '/workspace-handoff',
    requires = { placement.capability, workspaces.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local placements = child:require(placement.capability)
      local workspaceService = child:require(workspaces.capability)
      placements:addHandoff(child, {
        claim = function(window: lunette.Window): placement.LaunchHandoff?
          local process = window.process
          return launches.takeHandoff(pending, if process then process.id else nil, window.appId, window.id)
        end,
      })
      child:effect(function(): () -> ()
        holdWorkspace = function(): placement.LaunchHandoff
          local id = workspaceService:active().id
          return { workspaceTarget = id, hold = workspaceService:hold(child, id) }
        end
        return function()
          holdWorkspace = nil
          for _, launched in pending do
            launched.handoff = nil
          end
        end
      end)
    end,
  }).definition)

  ruleService:addSource(context, {
    name = NAME,
    precedence = PRECEDENCE,
    resolve = function(window: lunette.Window): rules.Properties?
      local process = window.process
      local pose = launches.claim(pending, if process then process.id else nil, window.appId, window.id)
      return if pose then { pose = pose } else nil
    end,
  })

  context:on {
    event = lunette.onProcessExited,
    run = function(event: lunette.ProcessExitedEvent): ()
      local launched = launches.forget(pending, event.process.id)
      if not launched then
        return
      elseif event.outcome == 'spawnFailed' then
        warn(`Could not start {launched.name}`, event.message)
      elseif event.outcome == 'signalled' then
        launches.finish(ended, launched, `Signal {event.signal} ended it.`)
      else
        local failed = event.code ~= nil and event.code ~= 0
        launches.finish(ended, launched, if failed then `It ended with status {event.code}.` else nil)
      end
    end,
  }
  context:on {
    event = lunette.onWindowOpened,
    run = function(_event: lunette.WindowOpenedEvent): ()
      launches.opened(ended)
    end,
  }

  installed:onChanged(context, {
    run = function(): ()
      registration:update { disabledReason = reason() or false }
    end,
  })
  frames:onUpdate(context, {
    phase = 'scene',
    run = function(dt: number): ()
      launches.age(pending, dt)
      for _, launch in launches.overdue(ended, dt) do
        warn(`{launch.name} closed without opening a window`, `{launch.reason or HANDED_OVER} {IN_LOG}`)
      end
    end,
  })
end

return plugin.consumer<<Config, Settings>> {
  name = NAME,
  schema = config.schema,
  requires = { applications.capability, frame.capability, menu.capability, rules.capability },
  init = init,
}
