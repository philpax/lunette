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
  -- Whether a bindings provider runs, so a context that another plugin holds can be active. A plugin that reacts to a
  -- context it does not hold, such as the mouse cursor to the payload context, reads it with `applies` only then.
  read connected: (Set) -> boolean,
  -- The modifier that the bindings service takes as the lunette modifier, which a mechanism matches its own mouse
  -- gestures against. While no bindings provider runs, it is the shipped default, Super.
  read modifier: (Set) -> lunette.ModifierName,
  -- The chord modifiers that a mouse gesture counts as held now, which include the lunette modifier while the leader has
  -- armed lunette, or nil while no bindings provider runs.
  read modifiers: (Set) -> { [lunette.ModifierName]: boolean }?,
  -- Whether the leader has armed lunette for the next chord or mouse gesture.
  read armed: (Set) -> boolean,
  -- Whether the bindings service would run a binding of the context for this press now. False while no provider runs.
  read runsIn: (Set, bindings.Context, bindings.Press) -> boolean,
  -- The claim on a route now, or nil without one or while no bindings provider runs.
  read claimed: (Set, bindings.Route) -> bindings.Claim?,
  -- Holds the context active for exactly the named input methods, including across restarts of the bindings
  -- provider. An empty list releases it.
  read hold: (Set, bindings.Context, { read [number]: bindings.Method }) -> (),
}

-- What a plugin tells the bindings service beside its bindings.
export type Hooks = {
  -- Whether the plugin claims the physical keys, or the mouse's buttons and wheel, now, and for whom.
  read claims: { [bindings.Route]: () -> bindings.Claim? }?,
  -- Runs when a key reaches no target because the keys are lunette's.
  read swallowed: (() -> ())?,
  -- Whether the plugin spends a press of the leader itself, so that the press does not arm lunette.
  read spendsLeader: (() -> boolean)?,
}

type Connection = {
  read service: bindings.Service,
  read owner: plugin.Context,
  read modifier: lunette.ModifierName,
}

local DEFAULT_MODIFIER: lunette.ModifierName = 'logo'

-- `name` names the child activation. The specs are registered in their order each time a provider connects.
function registrations.connect(context: plugin.Context, name: string, specs: { bindings.Spec }, hooks: Hooks?): Set
  local handles: { [string]: bindings.Registration } = {}
  -- The methods each context is wanted for, and the effect that holds it for each method.
  local wanted: { [bindings.Context]: { [bindings.Method]: boolean } } = {}
  local entered: { [bindings.Context]: { [bindings.Method]: plugin.Effect } } = {}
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
    for held, methods in wanted do
      local effects: { [bindings.Method]: plugin.Effect } = entered[held] or {}
      entered[held] = effects
      for _, method in bindings.METHODS do
        local effect = effects[method]
        if methods[method] and not effect then
          effects[method] = current.service:enter(current.owner, held, { method })
        elseif not methods[method] and effect then
          effects[method] = nil
          effect:dispose()
        end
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
      local claims = hooks and hooks.claims
      if claims then
        for route, answer in claims do
          service:claims(child, route, answer)
        end
      end
      local swallowed = hooks and hooks.swallowed
      if swallowed then
        service:onSwallowed(child, { run = swallowed })
      end
      local spendsLeader = hooks and hooks.spendsLeader
      if spendsLeader then
        service:spendsLeader(child, spendsLeader)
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
    connected = function(_self: Set): boolean
      local current = connection
      return current ~= nil and current.owner:active()
    end,
    modifier = function(_self: Set): lunette.ModifierName
      local current = connection
      return if current and current.owner:active() then current.modifier else DEFAULT_MODIFIER
    end,
    modifiers = function(_self: Set): { [lunette.ModifierName]: boolean }?
      local current = connection
      return if current and current.owner:active() then current.service:modifiers() else nil
    end,
    armed = function(_self: Set): boolean
      local current = connection
      return current ~= nil and current.owner:active() and current.service:armed()
    end,
    runsIn = function(_self: Set, name: bindings.Context, press: bindings.Press): boolean
      local current = connection
      return current ~= nil and current.owner:active() and current.service:runsIn(name, press)
    end,
    claimed = function(_self: Set, route: bindings.Route): bindings.Claim?
      local current = connection
      return if current and current.owner:active() then current.service:claimed(route) else nil
    end,
    hold = function(_self: Set, held: bindings.Context, methods: { read [number]: bindings.Method }): ()
      local chosen: { [bindings.Method]: boolean } = {}
      for _, method in methods do
        chosen[method] = true
      end
      local before = wanted[held] or {}
      local changed = false
      for _, method in bindings.METHODS do
        if (before[method] == true) ~= (chosen[method] == true) then
          changed = true
        end
      end
      if not changed then
        return
      end
      wanted[held] = chosen
      sync()
    end,
  }
end

return registrations
