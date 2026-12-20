-- Registers a plugin's bindings with the bindings service through a child activation that connects to it optionally,
-- so the plugin registers them at activation whenever a bindings provider runs, again after the provider restarts,
-- and keeps acting on its inputs through an outage. It answers whether each binding applies now, which key the
-- lunette modifier is, and holds the binding contexts that the plugin's state makes active.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'

local registrations = {}

export type Set = {
  -- Whether the plugin acts on the named binding's inputs of the method now. While no bindings provider runs, every
  -- binding applies, so an outage never takes an input away from its mechanism.
  read applies: (Set, string, bindings.Method) -> boolean,
  -- The modifier that the bindings service takes as the lunette modifier, which a mechanism matches its own mouse
  -- gestures against. While no bindings provider runs, it is the shipped default, Super.
  read modifier: (Set) -> lunette.ModifierName,
  -- Holds the context active while `on` is true, including across restarts of the bindings provider.
  read hold: (Set, bindings.Context, boolean) -> (),
}

type Connection = {
  read service: bindings.Service,
  read owner: plugin.Context,
  read modifier: lunette.ModifierName,
}

local DEFAULT_MODIFIER: lunette.ModifierName = 'logo'

-- `name` names the child activation. The specs are registered in their order each time a provider connects.
function registrations.connect(context: plugin.Context, name: string, specs: { bindings.Spec }): Set
  local handles: { [string]: bindings.Registration } = {}
  local wanted: { [bindings.Context]: boolean } = {}
  local entered: { [bindings.Context]: plugin.Effect } = {}
  local connection: Connection? = nil
  local known: { [string]: boolean } = {}
  for _, spec in specs do
    known[spec.name] = true
  end

  local function sync(): ()
    local current = connection
    if not current or not current.owner:active() then
      return
    end
    for held, on in wanted do
      local effect = entered[held]
      if on and not effect then
        entered[held] = current.service:enter(current.owner, held)
      elseif not on and effect then
        entered[held] = nil
        effect:dispose()
      end
    end
  end

  context:child(plugin.consumer<<{}, {}>>({
    name = name,
    requires = { bindings.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local service: bindings.Service = child:require(bindings.capability)
      local registered: { [string]: bindings.Registration } = {}
      for _, spec in specs do
        registered[spec.name] = service:register(child, spec)
      end
      -- The modifier is a setting of the bindings provider, so it holds for this connection.
      local modifier = service:list().modifier
      child:effect(function(): () -> ()
        handles = registered
        connection = table.freeze { service = service, owner = child, modifier = modifier }
        sync()
        return function(): ()
          connection = nil
          handles = {}
          table.clear(entered)
        end
      end)
    end,
  }).definition)

  return table.freeze {
    applies = function(_self: Set, binding: string, method: bindings.Method): boolean
      if not known[binding] then
        error('binding registrations: ' .. binding .. ' is not one of the registered bindings', 2)
      end
      local current = connection
      if not current or not current.owner:active() then
        return true
      end
      local handle = handles[binding]
      return handle ~= nil and handle:applies(method)
    end,
    modifier = function(_self: Set): lunette.ModifierName
      local current = connection
      return if current and current.owner:active() then current.modifier else DEFAULT_MODIFIER
    end,
    hold = function(_self: Set, held: bindings.Context, on: boolean): ()
      if wanted[held] == on then
        return
      end
      wanted[held] = on
      sync()
    end,
  }
end

return registrations
