-- Provides the desktop-wide undo history, which its factory keeps across activations, so a restart of this plugin keeps
-- the entries and the position. It registers the undo and redo bindings, contributes Undo and Redo to the menu and to
-- the panel context menu, each labelled with the entry it would apply, and shows why an undo or a redo stopped.

local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/history'
local menu = require '@lunette-contracts/menu'
local notifications = require '@lunette-contracts/notifications'
local vocabulary = require '@lunette-contracts/vocabulary'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local registrations = require '@lunette-plugins/input/binding-registrations'
local config = require '@self/config'
local service = require '@self/private/service'
local timeline = require '@self/private/timeline'

local history = {}

export type Config = config.Config
export type Settings = config.Settings

type Direction = contract.Direction
type Empty = {}

local TITLES: { [Direction]: string } = { undo = 'Undo', redo = 'Redo' }
local NOTHING: { [Direction]: string } = { undo = 'Nothing to undo', redo = 'Nothing to redo' }
local DIRECTIONS: { Direction } = { 'undo', 'redo' }

local function run(provided: contract.Service, direction: Direction): ()
  if direction == 'undo' then
    provided:undo()
  else
    provided:redo()
  end
end

-- Keeps one menu action and one panel action per direction, both registered again under new tokens whenever their
-- label changes, so a row that showed one entry never applies another. The panel action applies the desktop-wide
-- history whichever panel's context menu lists it.
local function menuActions(provided: contract.Service, connect: (() -> ()?) -> ()): plugin.Definition<Empty>
  return plugin.consumer<<Empty, Empty>>({
    name = 'history/menu',
    requires = { menu.capability },
    init = function(child: plugin.Context, _settings: Empty): ()
      local menus: menu.Service = child:require(menu.capability)
      local shown: {
        [Direction]: { label: string, registration: menu.Registration, panel: menu.Registration },
      } =
        {}
      local function refresh(): ()
        if not child:active() then
          return
        end
        local view = provided:view()
        for _, direction in DIRECTIONS do
          local entry = view.entries[if direction == 'undo' then view.position else view.position + 1]
          local label = if entry then TITLES[direction] .. ' ' .. entry.label else TITLES[direction]
          local current = shown[direction]
          if current == nil or current.label ~= label then
            if current then
              current.registration:dispose()
              current.panel:dispose()
            end
            local function apply(): ()
              if child:active() then
                run(provided, direction)
              end
            end
            shown[direction] = {
              label = label,
              registration = menus:register(child, {
                id = 'history/' .. direction,
                label = label,
                group = 'History',
                order = if direction == 'undo' then 1 else 2,
                disabledReason = if entry then nil else NOTHING[direction],
                run = apply,
              }),
              panel = menus:registerPanelAction(child, {
                id = 'history/' .. direction,
                label = label,
                group = 'History',
                disabledReason = if entry
                  then nil
                  else function(_surface: vocabulary.Surface): string?
                    return NOTHING[direction]
                  end,
                run = function(_surface: vocabulary.Surface): ()
                  apply()
                end,
              }),
            }
          end
        end
      end
      refresh()
      child:effect(function(): () -> ()
        connect(refresh)
        return function(): ()
          connect(nil)
          table.clear(shown)
        end
      end)
    end,
  }).definition
end

local function define(): plugin.Definition<Config>
  -- The factory's state outlives each activation. A source reload runs the module again and makes a new factory, which
  -- starts empty.
  local state = timeline.new()
  return plugin.provider<<Config, Settings, contract.Service>>({
    name = 'history',
    capability = contract.capability,
    schema = config.schema,
    build = function(context: plugin.Context, settings: Settings): contract.Service
      local notifier = plugin.connectOptional(context, 'history/notifications', notifications.capability)
      local refreshMenu: (() -> ())? = nil
      local provided = service.new(context, state, {
        now = function(): number
          return lovr.timer.getTime()
        end,
        limits = { capacity = settings.capacity, interval = settings.mergeInterval },
        changed = function(): ()
          local refresh = refreshMenu
          if refresh then
            refresh()
          end
        end,
        refused = function(direction: Direction, label: string, reason: string): ()
          local title = 'Cannot ' .. string.lower(TITLES[direction]) .. ' ' .. label
          logging.report(title .. ': ' .. reason, 'warn')
          local connection = notifier()
          if connection then
            connection.service:notify(connection.owner, { title = title, body = reason, level = 'warning' })
          end
        end,
      })
      registrations.connect(context, 'history/bindings', {
        {
          name = 'undo',
          title = 'Undo',
          description = 'Reverts the last change in the history.',
          context = 'always',
          keyboardMouse = { inputs = { { kind = 'key', controls = { 'z' }, modifiers = { 'lunette' } } } },
          offered = function(): boolean
            return state.position > 0
          end,
          run = function(): ()
            if context:active() then
              provided:undo()
            end
          end,
        },
        {
          name = 'redo',
          title = 'Redo',
          description = 'Applies the last undone change again.',
          context = 'always',
          keyboardMouse = { inputs = { { kind = 'key', controls = { 'z' }, modifiers = { 'lunette', 'shift' } } } },
          offered = function(): boolean
            return state.position < #state.entries
          end,
          run = function(): ()
            if context:active() then
              provided:redo()
            end
          end,
        },
      })
      context:child(menuActions(provided, function(refresh: (() -> ())?): ()
        refreshMenu = refresh
      end))
      return provided
    end,
  }).definition
end

history.definition = define

return history
