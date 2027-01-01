-- Persists panel arrangements and properties across provider outages. Quit saves without vetoing quit.

local plugin = require '@lunette-plugin'
local adapter = require '@lunette-plugin/adapter'
local schema = require '@lunette-plugin/schema'
local arrangementContract = require '@lunette-contracts/arrangement'
local migration = require '@lunette-contracts/arrangement-migration'
local drops = require '@lunette-contracts/drops'
local frame = require '@lunette-contracts/frame'
local panels = require '@lunette-contracts/panels'
local returningWindows = require '@lunette-contracts/returning-windows'
local rules = require '@lunette-contracts/rules'
local tags = require '@lunette-contracts/tags'
local uiHost = require '@lunette-contracts/ui-host'
local state = require '@self/private/state'
local config = require '@self/config'

local arrangement = {}

export type Config = config.Config
export type Settings = config.Settings

local required: plugin.Declaration = {
  drops.capability,
  frame.capability,
  panels.capability,
  rules.capability,
  tags.capability,
}

local function define(): plugin.Definition<Config>
  local made: state.State? = nil
  local madeFor: Settings? = nil
  -- State is reused across activations with the same settings, so held slots survive provider outages.
  local function stateFor(settings: Settings): state.State
    local current = made
    if
      current
      and madeFor
      and madeFor.file == settings.file
      and madeFor.recognitionTime == settings.recognitionTime
    then
      return current
    end
    local fresh = state.new(settings.file, settings.recognitionTime)
    made, madeFor = fresh, settings
    return fresh
  end
  local defaults = config.schema.parse({}, 'plugin desktop/persistence')
  local function resolve(wanted: unknown): Settings
    return config.schema.resolve(wanted, defaults, 'plugin desktop/persistence')
  end
  -- The services publish together and share the same activation.
  return adapter.define<<Config>>({
    name = 'desktop/persistence',
    provides = { arrangementContract.capability, migration.capability, returningWindows.capability },
    requires = required,
    init = function(context: plugin.Context, wanted: Config, publish: adapter.Publisher): ()
      local settings = resolve(wanted)
      -- The toolkit host is optional: native properties persist without it, and its panels join the store when it
      -- appears. The getter has no connect notification, so the store polls it.
      local uiHostGetter = plugin.connectOptional(context, 'desktop/ui-host', uiHost.capability)
      local frameService: frame.Service = context:require(frame.capability)
      local service, bridge, returns, queueSave = stateFor(settings):bind(
        context,
        context:require(panels.capability),
        context:require(tags.capability),
        context:require(rules.capability),
        frameService,
        uiHostGetter
      )
      local dropService: drops.Service = context:require(drops.capability)
      dropService:onDropped(context, {
        run = function(drop: drops.Drop): ()
          queueSave(drop.surface)
        end,
      })
      frameService:onQuit(context, {
        run = function(): ()
          local written, message = service:save()
          if not written then
            error('arrangement was not saved: ' .. tostring(message))
          end
        end,
      })
      publish:provide(arrangementContract.capability, service)
      publish:provide(migration.capability, bridge)
      publish:provide(returningWindows.capability, returns)
    end,
  }, { schema = schema.default(config.schema)(defaults).inspect(), resolve = resolve })
end

arrangement.definition = define

return arrangement
