-- Holds every binding that plugins register, decides in desktop composition order which of them hold their inputs,
-- executes the key chords it binds during the frame provider's binding phase, and withholds a pressed modifier while a
-- bound chord or mouse gesture could still follow it. See README.md.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/bindings'
local frame = require '@lunette-contracts/frame'
local inspection = require '@lunette-contracts/inspection'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local config = require '@self/config'
local identity = require '@self/private/identity'
local resolution = require '@self/private/resolution'
local withholding = require '@self/private/withholding'
local native = require '@self/private/native'

export type Config = config.Config
export type Settings = config.Settings
export type Service = contract.Service

local SPEC_KEYS: { string } = {
  'name',
  'description',
  'context',
  'availability',
  'keyboardMouse',
  'controllers',
  'hands',
  'run',
  'repeats',
  'recovery',
}

local CONTEXT_NAMES: { [string]: boolean } = {}
for _, description in contract.CONTEXTS do
  CONTEXT_NAMES[description.name] = true
end

local METHOD_NAMES: { [string]: boolean } = {}
for _, method in contract.METHODS do
  METHOD_NAMES[method] = true
end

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
  read description: string,
  read owner: plugin.Owner,
  read candidate: resolution.Candidate,
  read run: ((contract.Press) -> ())?,
  read repeats: boolean,
  refused: string?,
}

type Native = { read binding: native.Binding, read methods: { [contract.Method]: identity.Method } }

-- Answers a problem with a spec's fields other than its inputs, or nil.
local function problemOf(raw: { [unknown]: unknown }): string?
  local name = raw.name
  if
    type(name) ~= 'string'
    or not string.match(name, '^[a-z0-9%-]+$')
    or string.find(name, '^%-')
    or string.find(name, '%-$')
    or string.find(name, '%-%-')
  then
    return 'name is lowercase words joined by hyphens, not ' .. tostring(name)
  end
  local description = raw.description
  if type(description) ~= 'string' or description == '' then
    return 'description is a nonempty string, not ' .. tostring(description)
  end
  local context = raw.context
  if type(context) ~= 'string' or not CONTEXT_NAMES[context] then
    return 'context is one of the binding contexts, not ' .. tostring(context)
  end
  local availability = raw.availability
  if availability ~= nil and availability ~= 'simulator' then
    return 'availability is simulator or absent, not ' .. tostring(availability)
  end
  if raw.run ~= nil and type(raw.run) ~= 'function' then
    return 'run is a function, not a ' .. type(raw.run)
  end
  if raw.repeats ~= nil and type(raw.repeats) ~= 'boolean' then
    return 'repeats is a boolean, not a ' .. type(raw.repeats)
  end
  if raw.repeats == true and raw.run == nil then
    return 'repeats needs run, because the broker repeats only a binding it runs'
  end
  if raw.recovery ~= nil and type(raw.recovery) ~= 'boolean' then
    return 'recovery is a boolean, not a ' .. type(raw.recovery)
  end
  return nil
end

-- A chord the broker can run: a tapped key input.
local function hasChord(methods: { [contract.Method]: identity.Method }): boolean
  local inputs = methods.keyboardMouse
  if not inputs then
    return false
  end
  for _, input in inputs.inputs do
    if input.kind == 'key' and identity.has(input.gestures, 'tap' :: contract.Gesture) then
      return true
    end
  end
  return false
end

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
  local state = withholding.new()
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

  local order: { Record } = {}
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
    for index, record in records do
      local outcome = decided[index]
      local reason: string? = if outcome then outcome else nil
      if reason and record.refused ~= reason then
        logging.report(`bindings: {record.id} is refused: {reason}`, 'warn')
      end
      record.refused = reason
    end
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

  local hooks: withholding.Hooks = {
    couldMatch = function(holding: withholding.Held): boolean
      return resolution.couldMatch(candidates, outcomes, holding, current)
    end,
    matchKey = function(event: frame.HostKeyEvent, holding: withholding.Held): withholding.Match?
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
    matchMouse = function(control: contract.MouseControl, holding: withholding.Held): boolean
      return resolution.matchMouse(candidates, outcomes, control, identity.chordString(holding), current)
    end,
    forward = function(event: frame.HostKeyEvent): ()
      frameService:forwardKey(event)
    end,
    isDown = function(key: KeyCode): boolean
      return frameService:isKeyDown(key)
    end,
  }

  local function applies(record: Record, method: contract.Method): boolean
    local index = table.find(order, record)
    if not context:active() or not index or record.refused or not record.candidate.methods[method] then
      return false
    end
    if method == 'keyboardMouse' and state.passing then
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
        elseif candidate.context == 'mirror-passthrough' then
          reservation = 'mirror-passthrough'
        end
      end
      result[#result + 1] = table.freeze {
        id = record.id,
        entry = record.entry,
        name = record.name,
        description = record.description,
        context = candidate.context,
        availability = candidate.availability,
        keyboardMouse = described(candidate.methods.keyboardMouse),
        controllers = described(candidate.methods.controllers),
        hands = described(candidate.methods.hands),
        executor = if record.run then 'broker' else 'mechanism',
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
        description = binding.description,
        context = 'always',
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
        withheld = #state.pending,
        passthrough = state.armed,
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
    register = function(_self: Service, owner: contract.Owner, spec: contract.Spec): contract.Registration
      if type(spec) ~= 'table' then
        error('bindings register: a binding is a table of fields, not a ' .. type(spec), 2)
      end
      plugin.rejectUnknownFields('bindings register', spec, SPEC_KEYS, 2)
      local raw = (spec :: unknown) :: { [unknown]: unknown }
      local problem = problemOf(raw)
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
      if spec.run and not hasChord(methods) then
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
        description = spec.description,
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
    enter = function(
      _self: Service,
      owner: contract.Owner,
      name: contract.Context,
      given: { read [number]: contract.Method }
    ): plugin.Effect
      if type(name) ~= 'string' or not CONTEXT_NAMES[name] then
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
        for _, method in methods do
          counts[method] = (counts[method] or 0) + 1
        end
        return function(): ()
          for _, method in methods do
            counts[method] -= 1
          end
        end
      end)
    end,
  }

  frameService:onKey(context, {
    phase = 'binding',
    run = function(event: frame.HostKeyEvent): boolean?
      return withholding.key(state, event, identity.chordOf(event.modifiers), hooks)
    end,
  })
  frameService:onMouse(context, {
    run = function(event: frame.HostMouseEvent): ()
      withholding.mouse(state, event, hooks)
    end,
  })
  frameService:onUpdate(context, {
    phase = 'input',
    run = function(): ()
      withholding.update(state, hooks)
    end,
  })
  frameService:onUpdate(context, {
    phase = 'overlay',
    run = function(): ()
      withholding.settle(state)
    end,
  })
  -- Ending capture sends no releases, so a forwarded press from capture ends with it, and the frame's key state, which
  -- capture's end clears, shows which withheld modifiers it released.
  context:on {
    event = lunette.onInputCaptureChanged,
    run = function(event: lunette.InputCaptureChangedEvent): ()
      if event.change == 'ended' then
        withholding.sourceEnded(state, 'capture')
        withholding.update(state, hooks)
      end
    end,
  }
  -- A withheld modifier reaches delivery when the broker stops, so an outage never swallows one.
  context:effect(function(): () -> ()
    return function(): ()
      state.armed = false
      withholding.flush(state, hooks)
    end
  end)

  local label: { [string]: string } = { logo = 'Super', alt = 'Alt', control = 'Ctrl' }
  service:register(context, {
    name = 'modifier',
    description = 'Marks a chord or a mouse gesture as a lunette binding.',
    context = 'always',
    keyboardMouse = {
      label = label[modifier],
      inputs = { { kind = 'key', controls = MODIFIER_KEYS[modifier], gestures = { 'hold' } } },
    },
  })
  service:register(context, {
    name = 'passthrough',
    description = 'Forwards the next chord or mouse gesture to the focused application unchanged.',
    context = 'always',
    keyboardMouse = { inputs = { { kind = 'key', controls = { 'escape' }, modifiers = { 'lunette' } } } },
    run = function(): ()
      withholding.arm(state)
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
