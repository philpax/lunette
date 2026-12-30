-- Validates the fields of a binding registration other than its inputs, which `identity` validates.
local contract = require '@lunette-contracts/bindings'
local identity = require './identity'

local spec = {}

spec.FIELDS = {
  'name',
  'title',
  'description',
  'context',
  'subject',
  'availability',
  'keyboardMouse',
  'controllers',
  'hands',
  'run',
  'repeats',
  'recovery',
  'offered',
}

-- The names of the binding contexts.
local CONTEXT_NAMES: { [string]: boolean } = {}
for _, description in contract.CONTEXTS do
  CONTEXT_NAMES[description.name] = true
end
spec.CONTEXTS = CONTEXT_NAMES

-- Answers a problem with a spec's fields other than its inputs, or nil.
function spec.problem(raw: { [unknown]: unknown }): string?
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
  local title = raw.title
  if type(title) ~= 'string' or not string.match(title, '%S') or string.find(title, '[\r\n]') then
    return 'title is a few words on one line, not ' .. tostring(title)
  end
  local description = raw.description
  if type(description) ~= 'string' or description == '' then
    return 'description is a nonempty string, not ' .. tostring(description)
  end
  local context = raw.context
  if type(context) ~= 'string' or not CONTEXT_NAMES[context] then
    return 'context is one of the binding contexts, not ' .. tostring(context)
  end
  local subject = raw.subject
  if subject ~= nil and subject ~= 'panel' and subject ~= 'session' then
    return 'subject is panel or session, not ' .. tostring(subject)
  end
  local availability = raw.availability
  if availability ~= nil and availability ~= 'simulator' then
    return 'availability is simulator or absent, not ' .. tostring(availability)
  end
  if raw.run ~= nil and type(raw.run) ~= 'function' then
    return 'run is a function, not a ' .. type(raw.run)
  end
  if raw.offered ~= nil and type(raw.offered) ~= 'function' then
    return 'offered is a function, not a ' .. type(raw.offered)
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
function spec.hasChord(methods: { [contract.Method]: identity.Method }): boolean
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

return spec
