-- Holds every binding that plugins register, decides in desktop composition order which of them hold their inputs,
-- executes the key chords it binds during the frame provider's binding phase, and owns the leader. See README.md.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/bindings'
local frame = require '@lunette-contracts/frame'
local inspection = require '@lunette-contracts/inspection'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local listeners = require '@lunette-plugins/registration/listeners'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local config = require '@self/config'
local identity = require '@self/private/identity'
local resolution = require '@self/private/resolution'
local broker = require '@self/private/broker'
local native = require '@self/private/native'
local specs = require '@self/private/spec'

export type Config = config.Config
export type Settings = config.Settings
export type Service = contract.Service

local METHOD_NAMES: { [string]: boolean } = {}
for _, method in contract.METHODS do
  METHOD_NAMES[method] = true
end

-- The id of the leader's binding, whose chord the broker matches ahead of every other.
local LEADER = 'bindings.leader'

-- The keys of each lunette modifier, which the modifier binding holds.
local MODIFIER_KEYS: { [string]: { KeyCode } } = {
  logo = { 'lgui', 'rgui' },
  alt = { 'lalt' },
  control = { 'lctrl', 'rctrl' },
}

type Record = {
  read id: string,
  read entry: string,
  read name: string,
  read title: string,
  read description: string,
  read subject: contract.Subject,
  read owner: plugin.Owner,
  read candidate: resolution.Candidate,
  read run: ((contract.Press) -> ())?,
  read repeats: boolean,
  -- Nil once it has raised, so a fault is reported once.
  offered: (() -> boolean)?,
  refused: string?,
}

type Native = { read binding: native.Binding, read methods: { [contract.Method]: identity.Method } }

local function described(method: identity.Method?): contract.Described?
  if not method then
    return nil
  end
  local inputs: { contract.Input } = {}
  for _, input in method.inputs do
    inputs[#inputs + 1] = input.input
  end
  return table.freeze { label = method.label, inputs = table.freeze(inputs) }
end

local function build(context: plugin.Context, settings: Settings): Service
  local frameService: frame.Service = context:require(frame.capability)
  local modifier = settings.modifier
  local state = broker.new(modifier)
  local heardArmed = listeners.new<<(boolean) -> ()>>(context)
  local heardSwallowed = listeners.new<<() -> ()>>(context)
  local heardChanged = listeners.new<<(contract.Change) -> ()>>(context)
  local leaderSpenders = plugin.ordered<<() -> boolean>>(context)
  local claimants: { [contract.Route]: plugin.Ordered<() -> contract.Claim?> } = {
    keys = plugin.ordered<<() -> contract.Claim?>>(context),
    mouse = plugin.ordered<<() -> contract.Claim?>>(context),
  }
  -- The first answer other than nil and false of the live owners, or nil. An owner that raises is reported and answers
  -- nothing.
  local function first<T>(label: string, questions: plugin.Ordered<() -> T>): T?
    for _, entry in questions:list() do
      if entry.active and context:owns(entry.owner) then
        local answer: T? = nil
        protected.call(label, function(): ()
          answer = entry.value()
        end)
        if answer then
          return answer
        end
      end
    end
    return nil
  end
  -- How many owners hold each context active for each input method.
  local held: { [contract.Context]: { [contract.Method]: number } } = {}

  -- The reserved inputs: default appearance in every context, and each native binding where it is reserved.
  local reserved: { resolution.Reserved } = {}
  local defaultAppearance =
    assert(identity.method({ inputs = { contract.DEFAULT_APPEARANCE } }, 'controllers', modifier))
  reserved[1] = table.freeze {
    id = 'the default appearance binding',
    where = 'every-context',
    method = 'controllers',
    input = defaultAppearance.inputs[1],
  } :: resolution.Reserved
  local leaderInput: contract.KeyInput = {
    kind = 'key',
    controls = { settings.leader.key :: any },
    modifiers = settings.leader.modifiers,
  }
  local leaderMethod, leaderProblem = identity.method({ inputs = { leaderInput } }, 'keyboardMouse', modifier)
  if not leaderMethod or broker.modifierOf(settings.leader.key) then
    error('bindings: the leader is a key with its modifiers: ' .. tostring(leaderProblem or settings.leader.key), 0)
  end
  local leader = leaderMethod.inputs[1]
  reserved[2] = table.freeze {
    id = LEADER,
    where = 'every-context',
    method = 'keyboardMouse',
    input = leader,
  } :: resolution.Reserved
  local natives: { Native } = {}
  for _, binding in native.bindings() do
    local methods: { [contract.Method]: identity.Method } = {}
    for _, method in contract.METHODS do
      local given: contract.Inputs? = if method == 'keyboardMouse'
        then binding.keyboardMouse
        elseif method == 'controllers' then binding.controllers
        else binding.hands
      if given ~= nil then
        local normal, problem = identity.method(given, method, modifier)
        if not normal then
          error('bindings: the native binding ' .. binding.entry .. '.' .. binding.name .. ' ' .. tostring(problem), 0)
        end
        methods[method] = normal
        for _, input in normal.inputs do
          reserved[#reserved + 1] = table.freeze {
            id = binding.entry .. '.' .. binding.name,
            where = binding.reserved,
            method = method,
            input = input,
          } :: resolution.Reserved
        end
      end
    end
    natives[#natives + 1] = { binding = binding, methods = methods }
  end

  local function changed(change: contract.Change): ()
    heardChanged:each('bindings: changed listener', function(run: (contract.Change) -> ()): ()
      run(change)
    end)
  end

  local order: { Record } = {}
  local byId: { [string]: Record } = {}
  local candidates: { resolution.Candidate } = {}
  local outcomes: { string | false } = {}
  local registry: plugin.Ordered<Record>

  local function resolve(): ()
    local records: { Record } = {}
    local list: { resolution.Candidate } = {}
    for _, entry in registry:list() do
      if entry.active then
        records[#records + 1] = entry.value
        list[#list + 1] = entry.value.candidate
      end
    end
    local decided = resolution.resolve(list, reserved)
    order, candidates, outcomes = records, list, decided
    table.clear(byId)
    for _, record in records do
      byId[record.id] = record
    end
    for index, record in records do
      local outcome = decided[index]
      local reason: string? = if outcome then outcome else nil
      if reason and record.refused ~= reason then
        logging.report(`bindings: {record.id} is refused: {reason}`, 'warn')
      end
      record.refused = reason
    end
    changed 'listing'
  end
  registry = plugin.ordered<<Record>>(context, resolve)

  local function simulating(): boolean
    local headset = lovr.headset
    return headset == nil or not headset.isActive()
  end

  local current: resolution.State = {
    active = function(name: contract.Context, method: contract.Method): boolean
      if name == 'always' then
        return true
      end
      local methods = held[name]
      return methods ~= nil and (methods[method] or 0) > 0
    end,
    available = function(availability: contract.Availability?): boolean
      return availability == nil or (availability == 'simulator' and simulating())
    end,
  }

  local function claimed(route: contract.Route): contract.Claim?
    if route == 'mouse' and current.active('payload', 'keyboardMouse') then
      return nil
    end
    return first('bindings: claims', claimants[route])
  end

  local hooks: broker.Hooks = {
    claimed = function(): contract.Claim?
      return claimed 'keys'
    end,
    swallowed = function(): ()
      heardSwallowed:each('bindings: swallowed listener', function(run: () -> ()): ()
        run()
      end)
    end,
    isLeader = function(key: KeyCode, holding: broker.Held): boolean
      return key == leader.controls[1] and identity.chordString(holding) == leader.chord
    end,
    spendsLeader = function(): boolean
      return first('bindings: spendsLeader', leaderSpenders) == true
    end,
    couldMatch = function(holding: broker.Held): boolean
      return resolution.within(holding, leader.modifiers)
        or resolution.couldMatch(
          candidates,
          outcomes,
          holding,
          current,
          { keys = claimed 'keys' ~= 'host', mouse = claimed 'mouse' ~= 'host' }
        )
    end,
    matchKey = function(event: frame.HostKeyEvent, holding: broker.Held, armed: boolean): broker.Match?
      if not armed and claimed 'keys' == 'host' then
        return nil
      end
      local index = resolution.matchKey(candidates, outcomes, event.key, identity.chordString(holding), current)
      local record = if index then order[index] else nil
      local run = if record then record.run else nil
      if not record or not run then
        return nil
      end
      local press: contract.Press = table.freeze {
        key = event.key,
        modifiers = event.modifiers,
        isRepeat = event.isRepeat,
      }
      return table.freeze {
        id = record.id,
        repeats = record.repeats,
        run = function(): ()
          protected.call('bindings: ' .. record.id, function(): ()
            run(press)
          end)
        end,
      }
    end,
    matchMouse = function(control: contract.MouseControl, holding: broker.Held, armed: boolean): boolean
      return (armed or claimed 'mouse' ~= 'host')
        and resolution.matchMouse(candidates, outcomes, control, identity.chordString(holding), current)
    end,
    forward = function(event: frame.HostKeyEvent): ()
      frameService:forwardKey(event)
    end,
    driving = function(): boolean
      return current.active('session', 'keyboardMouse')
    end,
    armed = function(armed: boolean): ()
      heardArmed:each('bindings: armed listener', function(run: (boolean) -> ()): ()
        run(armed)
      end)
    end,
  }
  local function holding(): broker.Held
    return broker.held(function(key: KeyCode): boolean
      return frameService:isKeyDown(key)
    end)
  end

  local function applies(record: Record, method: contract.Method): boolean
    local index = table.find(order, record)
    if not context:active() or not index or record.refused or not record.candidate.methods[method] then
      return false
    end
    if
      method == 'keyboardMouse'
      and not state.armed
      and resolution.pointed(record.candidate)
      and claimed 'mouse' == 'host'
    then
      return false
    end
    return resolution.live(candidates, outcomes, index, method, current)
      and not resolution.shadowed(candidates, outcomes, index, method, current)
  end

  local function listed(): { contract.Listed }
    local result: { contract.Listed } = {}
    for _, record in order do
      local candidate = record.candidate
      local reservation: contract.Reservation? = nil
      if not record.refused then
        if candidate.recovery then
          reservation = 'every-context'
        end
      end
      result[#result + 1] = table.freeze {
        id = record.id,
        entry = record.entry,
        name = record.name,
        title = record.title,
        description = record.description,
        context = candidate.context,
        subject = record.subject,
        availability = candidate.availability,
        keyboardMouse = described(candidate.methods.keyboardMouse),
        controllers = described(candidate.methods.controllers),
        hands = described(candidate.methods.hands),
        executor = if record.run or record.id == LEADER then 'broker' else 'mechanism',
        reserved = reservation,
        refused = record.refused,
      } :: contract.Listed
    end
    for _, item in natives do
      local binding = item.binding
      result[#result + 1] = table.freeze {
        id = binding.entry .. '.' .. binding.name,
        entry = binding.entry,
        name = binding.name,
        title = binding.title,
        description = binding.description,
        context = 'always',
        subject = 'session',
        availability = binding.availability,
        keyboardMouse = described(item.methods.keyboardMouse),
        controllers = described(item.methods.controllers),
        hands = described(item.methods.hands),
        executor = 'native',
        reserved = binding.reserved,
        refused = nil,
      } :: contract.Listed
    end
    return result
  end

  local service: Service
  service = {
    inspect = function(_self: Service): inspection.Snapshot
      local result: { inspection.Registration } = {}
      for _, record in order do
        result[#result + 1] =
          inspection.registration('handler', 'bindings.register', record.owner, record.id, context:owns(record.owner), {
            context = record.candidate.context,
            description = record.description,
            executor = if record.run then 'broker' else 'mechanism',
            refused = record.refused or false,
          })
      end
      local entered: { string } = {}
      for name, methods in held do
        for method, count in methods do
          if count > 0 then
            entered[#entered + 1] = name .. ':' .. method
          end
        end
      end
      table.sort(entered)
      return inspection.snapshot(result, {
        modifier = modifier,
        contexts = table.concat(entered, ' '),
        withheld = #state.withheld,
        armed = state.armed,
        native = #natives,
      })
    end,
    list = function(_self: Service): contract.Listing
      return table.freeze {
        contexts = contract.CONTEXTS,
        availabilities = contract.AVAILABILITIES,
        modifier = modifier,
        bindings = table.freeze(listed()),
      }
    end,
    offered = function(_self: Service, id: string, method: contract.Method): boolean
      local record = byId[id]
      if not record then
        for _, item in natives do
          if item.binding.entry .. '.' .. item.binding.name == id then
            return true
          end
        end
        return false
      end
      local index = table.find(order, record)
      if index and resolution.shadowed(candidates, outcomes, index, method, current) then
        return false
      end
      local ask, answer = record.offered, true
      if ask then
        local ok = protected.call('bindings: offered ' .. id, function(): ()
          answer = ask() == true
        end)
        if not ok then
          record.offered, answer = nil, true
        end
      end
      return answer
    end,
    register = function(_self: Service, owner: contract.Owner, spec: contract.Spec): contract.Registration
      if type(spec) ~= 'table' then
        error('bindings register: a binding is a table of fields, not a ' .. type(spec), 2)
      end
      plugin.rejectUnknownFields('bindings register', spec, specs.FIELDS, 2)
      local raw = (spec :: unknown) :: { [unknown]: unknown }
      local problem = specs.problem(raw)
      if problem then
        error('bindings register: ' .. problem, 2)
      end
      local methods: { [contract.Method]: identity.Method } = {}
      local count = 0
      for _, method in contract.METHODS do
        local given = raw[method]
        if given ~= nil then
          local normal, failure = identity.method(given, method, modifier)
          if not normal then
            error('bindings register: ' .. tostring(failure), 2)
          end
          methods[method] = normal
          count += 1
        end
      end
      if count == 0 then
        error('bindings register: a binding names its inputs for at least one input method', 2)
      end
      if spec.run and not specs.hasChord(methods) then
        error('bindings register: run needs a tapped key input for the broker to match', 2)
      end
      local entry = plugin.ownerEntry(owner)
      if entry == nil then
        error('bindings register: the owner is not a plugin context', 2)
      end
      local id = entry .. '.' .. spec.name
      for _, record in order do
        if record.id == id then
          error('bindings register: ' .. id .. ' is already registered', 2)
        end
      end
      local record: Record = {
        id = id,
        entry = entry,
        name = spec.name,
        title = spec.title,
        description = spec.description,
        subject = spec.subject or 'session',
        owner = owner,
        candidate = table.freeze {
          id = id,
          entry = entry,
          context = spec.context,
          availability = spec.availability,
          methods = table.freeze(methods),
          broker = spec.run ~= nil,
          recovery = spec.recovery == true,
        },
        run = spec.run,
        repeats = spec.repeats == true,
        offered = spec.offered,
        refused = nil,
      }
      local effect = registry:add(owner, record)
      return table.freeze {
        id = id,
        accepted = function(_handle: contract.Registration): boolean
          return context:active() and table.find(order, record) ~= nil and record.refused == nil
        end,
        applies = function(_handle: contract.Registration, method: contract.Method): boolean
          return applies(record, method)
        end,
        dispose = function(_handle: contract.Registration): ()
          effect:dispose()
        end,
      }
    end,
    claims = function(
      _self: Service,
      owner: contract.Owner,
      route: contract.Route,
      run: () -> contract.Claim?
    ): plugin.Effect
      if route ~= 'keys' and route ~= 'mouse' then
        error('bindings claims: the route is keys or mouse, not ' .. tostring(route), 2)
      elseif type(run) ~= 'function' then
        error('bindings claims: the answer is a function, not a ' .. type(run), 2)
      end
      return claimants[route]:add(owner, function(): contract.Claim?
        local claim = run()
        if claim ~= nil and claim ~= 'host' and claim ~= 'lunette' then
          error('bindings claims: a claim is host or lunette, not ' .. tostring(claim), 0)
        end
        return claim
      end)
    end,
    claimed = function(_self: Service, route: contract.Route): contract.Claim?
      if route ~= 'keys' and route ~= 'mouse' then
        error('bindings claimed: the route is keys or mouse, not ' .. tostring(route), 2)
      end
      return if context:active() then claimed(route) else nil
    end,
    onSwallowed = function(_self: Service, owner: contract.Owner, listener: contract.SwallowedListener): plugin.Effect
      context:checkOwner(owner)
      listeners.check('bindings onSwallowed', listener)
      return heardSwallowed:add(owner, listener.run)
    end,
    spendsLeader = function(_self: Service, owner: contract.Owner, run: () -> boolean): plugin.Effect
      if type(run) ~= 'function' then
        error('bindings spendsLeader: the answer is a function, not a ' .. type(run), 2)
      end
      return leaderSpenders:add(owner, run)
    end,
    armed = function(_self: Service): boolean
      return context:active() and state.armed
    end,
    onArmed = function(_self: Service, owner: contract.Owner, listener: contract.ArmedListener): plugin.Effect
      context:checkOwner(owner)
      listeners.check('bindings onArmed', listener)
      return heardArmed:add(owner, listener.run)
    end,
    modifiers = function(_self: Service): { [lunette.ModifierName]: boolean }
      return broker.effective(state, holding())
    end,
    enter = function(
      _self: Service,
      owner: contract.Owner,
      name: contract.Context,
      given: { read [number]: contract.Method }
    ): plugin.Effect
      if type(name) ~= 'string' or not specs.CONTEXTS[name] then
        error('bindings enter: the context is one of the binding contexts, not ' .. tostring(name), 2)
      end
      if name == 'always' then
        error('bindings enter: the always context is always active', 2)
      end
      if type(given) ~= 'table' or #given == 0 then
        error('bindings enter: a context is entered for a nonempty list of input methods', 2)
      end
      local methods: { contract.Method } = {}
      for _, method in given do
        if type(method) ~= 'string' or not METHOD_NAMES[method] then
          error(
            'bindings enter: an input method is one of '
              .. table.concat(contract.METHODS, ', ')
              .. ', not '
              .. tostring(method),
            2
          )
        end
        if not table.find(methods, method) then
          methods[#methods + 1] = method
        end
      end
      return context:acquire(owner, function(): () -> ()
        local counts = held[name] or {}
        held[name] = counts
        -- Only the first holder to enter and the last to leave change whether the context is active.
        local function count(step: number): ()
          local turned = false
          for _, method in methods do
            local before = counts[method] or 0
            counts[method] = before + step
            turned = turned or (before == 0) ~= (before + step == 0)
          end
          if turned then
            changed 'contexts'
          end
        end
        count(1)
        return function(): ()
          count(-1)
        end
      end)
    end,
    entered = function(_self: Service, name: contract.Context, method: contract.Method): boolean
      if type(name) ~= 'string' or not specs.CONTEXTS[name] then
        error('bindings entered: the context is one of the binding contexts, not ' .. tostring(name), 2)
      elseif type(method) ~= 'string' or not METHOD_NAMES[method] then
        error('bindings entered: the input method is one the contract lists, not ' .. tostring(method), 2)
      end
      return context:active() and current.active(name, method)
    end,
    runsIn = function(_self: Service, name: contract.Context, press: contract.Press): boolean
      if type(name) ~= 'string' or not specs.CONTEXTS[name] then
        error('bindings runsIn: the context is one of the binding contexts, not ' .. tostring(name), 2)
      elseif not context:active() or (not state.armed and claimed 'keys' == 'host') then
        return false
      end
      local chord = identity.chordString(broker.effective(state, identity.chordOf(press.modifiers)))
      local index = resolution.matchKey(candidates, outcomes, press.key, chord, current)
      local record = if index then order[index] else nil
      return record ~= nil and record.run ~= nil and record.candidate.context == name
    end,
    onChanged = function(_self: Service, owner: contract.Owner, listener: contract.ChangedListener): plugin.Effect
      context:checkOwner(owner)
      listeners.check('bindings onChanged', listener)
      return heardChanged:add(owner, listener.run)
    end,
  }

  frameService:onKey(context, {
    phase = 'binding',
    run = function(event: frame.HostKeyEvent): boolean?
      return broker.key(state, event, identity.chordOf(event.modifiers), hooks)
    end,
  })
  frameService:onKeyRelease(context, {
    phase = 'binding',
    run = function(event: frame.HostKeyRelease): ()
      broker.release(state, event, hooks)
    end,
  })
  frameService:onMouse(context, {
    phase = 'binding',
    run = function(event: frame.HostMouseEvent): boolean?
      return broker.mouse(state, event, holding(), hooks)
    end,
  })
  frameService:onUpdate(context, {
    phase = 'overlay',
    run = function(dt: number): ()
      broker.settle(state, dt, hooks)
    end,
  })
  -- Capture can end with no key held, which the frame then reports no release for, and with a button or a leader that
  -- still waits for more input.
  context:on {
    event = lunette.onInputCaptureChanged,
    run = function(event: lunette.InputCaptureChangedEvent): ()
      if event.change == 'ended' then
        broker.reset(state, hooks)
      end
    end,
  }

  local label: { [string]: string } = { logo = 'Super', alt = 'Alt', control = 'Ctrl' }
  service:register(context, {
    name = 'modifier',
    title = "Mark a gesture as lunette's",
    description = 'Marks a chord or a mouse gesture as a lunette binding.',
    context = 'always',
    keyboardMouse = {
      label = label[modifier],
      inputs = { { kind = 'key', controls = MODIFIER_KEYS[modifier], gestures = { 'hold' } } },
    },
  })
  service:register(context, {
    name = 'leader',
    title = 'Give lunette the next key',
    description = 'Arms lunette for the next chord or mouse gesture, as if the lunette modifier were held for it, '
      .. 'whichever target holds keyboard focus. Pressed twice, it goes to the focused application itself. Escape or '
      .. 'an unbound key disarms.',
    context = 'always',
    keyboardMouse = { inputs = { leaderInput } },
    recovery = true,
    -- While the host desktop has neither the keys nor the mouse, the modifier alone does the same.
    offered = function(): boolean
      return claimed 'keys' == 'host' or claimed 'mouse' == 'host'
    end,
  })
  return service
end

return plugin.provider<<Config, Settings, Service>> {
  name = 'bindings',
  schema = config.schema,
  capability = contract.capability,
  requires = { frame.capability },
  build = build,
}
