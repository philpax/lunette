-- Covers registration through the bindings service: ids, validation, inspection, composition order across restarts,
-- the lunette modifier setting, and what a mechanism's registrations answer.
local testing = require '@testing'
local expect = testing.expect
local plugin = require '@lunette-plugin'
local adapter = require '@lunette-plugin/adapter'
local management = require '@lunette-plugin/management'
local composition = require '@lunette-contracts/composition'
local contract = require '@lunette-contracts/bindings'
local frame = require '@lunette-plugins/session/frame'
local bindingsPlugin = require '@lunette-plugins/input/bindings'
local registrations = require '@lunette-plugins/input/binding-registrations'

local test = testing.suite()

type Seen = {
  service: contract.Service?,
  owner: adapter.Context?,
  registered: { [string]: contract.Registration },
}

local function seen(): Seen
  return { service = nil, owner = nil, registered = {} }
end

-- A plugin that registers the specs and keeps the service and its registrations.
local function registrant(name: string, specs: { contract.Spec }, into: Seen?): adapter.Definition<{}>
  return adapter.define {
    name = name,
    requires = { contract.capability },
    init = function(context: adapter.Context)
      local service = context:require(contract.capability)
      if into then
        into.owner = context
      end
      for _, spec in specs do
        local registration = service:register(context, spec)
        if into then
          into.service = service
          into.registered[registration.id] = registration
        end
      end
    end,
  }
end

local function chord(name: string, key: KeyCode, context: contract.Context?): contract.Spec
  return {
    name = name,
    title = 'Test',
    description = 'A test chord.',
    context = context or 'always',
    keyboardMouse = { inputs = { { kind = 'key', controls = { key }, modifiers = { 'lunette' } } } },
    run = function() end,
  }
end

local function grip(name: string, context: contract.Context): contract.Spec
  return {
    name = name,
    title = 'Test',
    description = 'A test grip.',
    context = context,
    controllers = { inputs = { { kind = 'controller', controls = { 'grip' }, gestures = { 'hold' } } } },
  }
end

local function find(service: contract.Service, id: string): contract.Listed
  for _, listed in service:list().bindings do
    if listed.id == id then
      return listed
    end
  end
  error('no binding ' .. id .. ' is listed', 2)
end

test('a registration takes its entry id, and inspection lists every registration and context', function()
  local session = testing.boot { 'frame', 'bindings' }
  local into = seen()
  session:use(registrant('hotkeys', { chord('toggle', 'g'), chord('clash', 'space') }, into))
  local service = assert(into.service)
  local toggle = into.registered['hotkeys.toggle']
  local clash = into.registered['hotkeys.clash']
  expect.truthy(toggle and toggle:accepted(), 'the chord is named by its entry and accepted')
  expect.falsy(clash:accepted(), 'the leader holds its chord')
  expect.falsy(clash:applies 'keyboardMouse', 'a refused binding does not apply')
  local listing = service:list()
  expect.equal(#listing.contexts, #contract.CONTEXTS, 'every context')
  expect.equal(listing.contexts[1].name, 'keyboard-manipulation', 'the most specific context first')
  expect.truthy(listing.contexts[#listing.contexts].description ~= '', 'each context has its description')
  expect.equal(listing.modifier, 'logo', 'the lunette modifier')
  local leader = find(service, 'bindings.leader')
  expect.equal(leader.executor, 'broker', 'the broker runs the leader chord')
  expect.equal(assert(leader.keyboardMouse).label, 'Super+Space', 'the leader label')
  expect.equal(assert(find(service, 'bindings.modifier').keyboardMouse).label, 'Super', 'the modifier label')
  local refused = find(service, 'hotkeys.clash')
  expect.equal(
    refused.refused,
    'its input overlaps the reserved input of bindings.leader',
    'a refused registration is listed with its reason'
  )
  local found = false
  for _, registration in service:inspect().registrations do
    if registration.name == 'hotkeys.clash' then
      found = registration.details.refused ~= false
    end
  end
  expect.truthy(found, 'the generic inspection reports the refusal')
  session:close()
end)

test('a malformed registration raises with the problem', function()
  local session = testing.boot { 'frame', 'bindings' }
  local into = seen()
  session:use(registrant('hotkeys', { chord('toggle', 'g') }, into))
  local service = assert(into.service)
  local owner = (session:observe(contract.capability).context :: any) :: plugin.Owner
  local function register(spec: { [string]: unknown }): () -> ()
    return function()
      service:register(owner, (spec :: any) :: contract.Spec)
    end
  end
  local inputs = { inputs = { { kind = 'key', controls = { 'f' } } } }
  expect.raises(
    register { name = 'Bad Name', title = 'Test', description = 'd', context = 'always', keyboardMouse = inputs },
    'name is'
  )
  expect.raises(
    register { name = 'x', title = 'Test', description = 'd', context = 'nowhere', keyboardMouse = inputs },
    'context is'
  )
  expect.raises(
    register { name = 'x', title = 'Test', description = 'd', context = 'always' },
    'at least one input method'
  )
  expect.raises(
    register { name = 'x', title = 'Test', description = 'd', context = 'always', keyboardMouse = inputs, extra = 1 },
    'extra'
  )
  expect.raises(
    register {
      name = 'x',
      title = 'Test',
      description = 'd',
      context = 'always',
      controllers = { inputs = { { kind = 'controller', controls = { 'grip' }, modifiers = { 'shift' } } } },
    },
    'unknown field modifiers'
  )
  expect.raises(
    register {
      name = 'x',
      title = 'Test',
      description = 'd',
      context = 'always',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'f' }, gestures = { 'wiggle' } } } },
    },
    'gestures%[1%] is not one of the gestures'
  )
  expect.raises(
    register {
      name = 'x',
      title = 'Test',
      description = 'd',
      context = 'always',
      controllers = { inputs = { { kind = 'controller', controls = { 'grip' } } } },
      run = function() end,
    },
    'run needs a tapped key input'
  )
  expect.raises(
    register { name = 'x', title = 'Test', description = 'd', context = 'always', keyboardMouse = inputs, repeats = true },
    'repeats needs run'
  )
  expect.raises(
    register {
      name = 'x',
      title = 'Test',
      description = 'd',
      context = 'always',
      keyboardMouse = inputs,
      repeats = 'yes',
    },
    'repeats is a boolean'
  )
  expect.raises(function()
    service:register(owner, chord('toggle', 'h'))
    service:register(owner, chord('toggle', 'j'))
  end, 'is already registered')
  session:close()
end)

test('a listed binding carries its title and what it acts on, the session unless it says otherwise', function()
  local session = testing.boot { 'frame', 'bindings' }
  local into = seen()
  session:use(registrant('hotkeys', { chord('toggle', 'g') }, into))
  local service, owner = assert(into.service), assert(into.owner)
  local inputs: contract.Inputs = { inputs = { { kind = 'key', controls = { 'f' } } } }
  service:register(owner, {
    name = 'fold',
    title = 'Fold a panel',
    description = 'Folds the panel under the cursor.',
    context = 'always',
    subject = 'panel',
    keyboardMouse = inputs,
  })
  local fold, toggle = find(service, 'hotkeys.fold'), find(service, 'hotkeys.toggle')
  expect.equal(fold.title .. ', ' .. fold.subject, 'Fold a panel, panel')
  expect.equal(toggle.subject, 'session', 'the default subject')
  expect.equal(find(service, 'native/capture.chord').title, 'Start or end capture', 'a native binding has a title')
  for wanted, spec: { [string]: unknown } in
    {
      ['title is a few words'] = { subject = 'panel' },
      ['title is a few words on one line'] = { title = 'two\nlines' },
      ['subject is panel or session'] = { title = 'Fold', subject = 'window' },
    }
  do
    spec.name, spec.description, spec.context, spec.keyboardMouse = 'other', 'd', 'always', inputs
    expect.raises(function()
      service:register(owner, spec :: any)
    end, wanted)
  end
  session:close()
end)

test('composition order decides a conflict whatever the registration order, across a restart and a restore', function()
  local into = seen()
  local managed: composition.Service? = nil
  local viewer = adapter.define {
    name = 'viewer',
    requires = { composition.capability, contract.capability },
    init = function(context: adapter.Context)
      managed = context:require(composition.capability)
      into.service = context:require(contract.capability)
    end,
  }
  local running = management.start(plugin.compose {
    { id = 'frame', definition = frame.definition },
    { id = 'bindings', definition = bindingsPlugin.definition },
    { id = 'early', definition = registrant('early', { chord('toggle', 'g'), grip('hold', 'grab') }) },
    { id = 'late', definition = registrant('late', { chord('toggle', 'g'), grip('hold', 'grab') }) },
    { id = 'viewer', definition = viewer },
  })
  local service = assert(into.service)
  local entries = assert(managed)
  local reason = 'it conflicts with early.toggle, which an earlier entry in desktop composition registered'
  expect.equal(find(service, 'late.toggle').refused, reason, 'the later entry is refused')
  expect.truthy(find(service, 'late.hold').refused, 'for a controller input too')
  entries:reload 'early'
  expect.equal(find(service, 'early.toggle').refused, nil, 'the restarted earlier entry still wins')
  expect.equal(find(service, 'late.toggle').refused, reason, 'though it registered after the later one')
  entries:remove 'early'
  expect.equal(find(service, 'late.toggle').refused, nil, 'without the earlier entry, the later one holds the chord')
  entries:restore 'early'
  expect.equal(find(service, 'late.toggle').refused, reason, 'a restored earlier entry withdraws it again')
  expect.equal(find(service, 'early.toggle').refused, nil, 'the restored entry holds the chord')
  running.runtime:close()
end)

test('the lunette modifier follows the bindings entry settings', function()
  local session = testing.boot {
    'frame',
    { id = 'bindings', definition = bindingsPlugin.definition, config = { modifier = 'alt' } },
  }
  local into = seen()
  session:use(registrant('hotkeys', { chord('toggle', 'g') }, into))
  local service = assert(into.service)
  expect.equal(service:list().modifier, 'alt', 'the setting')
  expect.equal(assert(find(service, 'bindings.leader').keyboardMouse).label, 'Alt+Space', 'the leader')
  expect.equal(assert(find(service, 'bindings.modifier').keyboardMouse).label, 'Alt', 'the modifier binding')
  expect.equal(assert(find(service, 'hotkeys.toggle').keyboardMouse).label, 'Alt+G', 'a plugin chord')
  session:close()
end)

test('a mechanism acts on its bindings through an outage, and not while refused or shadowed', function()
  local session = testing.boot { 'frame', 'bindings' }
  local sets: { [string]: registrations.Set } = {}
  local function mechanism(name: string, specs: { contract.Spec }): adapter.Definition<{}>
    return adapter.define {
      name = name,
      init = function(context: adapter.Context)
        sets[name] = registrations.connect(context, name .. '/bindings', specs)
      end,
    }
  end
  local rival = session:use(mechanism('rival', { grip('hold', 'always') }))
  session:use(mechanism('mover', { grip('hold', 'always'), chord('spin', 'r') }))
  session:use(mechanism('holder', { grip('hold', 'grab') }))
  local mover, holder = sets.mover, sets.holder
  expect.falsy(mover:applies('hold', 'controllers'), 'the earlier rival holds the grip')
  rival:disable()
  expect.truthy(mover:applies('hold', 'controllers'), 'the rival is gone')
  expect.falsy(holder:applies('hold', 'controllers'), 'a binding does not apply while its context is inactive')
  holder:hold('grab', { 'keyboardMouse' })
  expect.truthy(mover:applies('hold', 'controllers'), 'a context held for another input method shadows nothing here')
  expect.falsy(holder:applies('hold', 'controllers'), 'nor does it make the binding apply to controllers')
  holder:hold('grab', { 'controllers' })
  expect.falsy(mover:applies('hold', 'controllers'), 'a grab binding on the same input shadows it while held')
  expect.truthy(mover:applies('spin', 'keyboardMouse'), 'a binding on another input')
  expect.truthy(holder:applies('hold', 'controllers'), 'the shadowing binding')
  holder:hold('grab', {})
  expect.truthy(mover:applies('hold', 'controllers'), 'the grab ended')
  rival:enable()
  session.instances.bindings:disable()
  expect.truthy(mover:applies('hold', 'controllers'), 'every binding applies while no bindings provider runs')
  session.instances.bindings:enable()
  expect.falsy(mover:applies('hold', 'controllers'), 'the restarted provider takes the registrations again')
  holder:hold('grab', { 'controllers' })
  expect.truthy(holder:applies('hold', 'controllers'), 'the context is held again after the provider restarts')
  expect.raises(function()
    mover:applies('missing', 'controllers')
  end, 'is not one of the registered bindings')
  session:close()
end)

test('a context is entered for a nonempty list of input methods', function()
  local session = testing.boot { 'frame', 'bindings' }
  local into = seen()
  session:use(registrant('hotkeys', { chord('toggle', 'g') }, into))
  local service = assert(into.service)
  local owner = assert(into.owner)
  expect.raises(function()
    service:enter(owner, 'grab', {})
  end, 'nonempty list of input methods')
  expect.raises(function()
    service:enter(owner, 'grab', { 'feet' :: any })
  end, 'an input method is one of')
  expect.raises(function()
    service:enter(owner, 'always', { 'controllers' })
  end, 'always active')
  local effect = service:enter(owner, 'grab', { 'controllers', 'hands' })
  expect.equal(service:inspect().state.contexts, 'grab:controllers grab:hands', 'inspection names each method')
  effect:dispose()
  expect.equal(service:inspect().state.contexts, '', 'disposing the effect leaves the context')
  session:close()
end)

test('a listener hears when the listing changes and when a context becomes active or inactive', function()
  local session = testing.boot { 'frame', 'bindings' }
  local into, listening = seen(), seen()
  session:use(registrant('hotkeys', { chord('toggle', 'g') }, into))
  session:use(registrant('listener', { chord('list', 'l') }, listening))
  local service, owner = assert(into.service), assert(into.owner)
  local heard: { string } = {}
  -- Another plugin's owner, because an owner hears nothing while one of its own effects ends.
  service:onChanged(assert(listening.owner), {
    run = function(change: contract.Change): ()
      local active = service:entered('grab', 'keyboardMouse')
      heard[#heard + 1] = if change == 'contexts' then `grab {active}` else change
    end,
  })
  local function since(): string
    local text = table.concat(heard, ', ')
    table.clear(heard)
    return text
  end
  local first = service:enter(owner, 'grab', { 'keyboardMouse' })
  expect.equal(since(), 'grab true', 'the first holder makes the context active')
  expect.falsy(service:entered('grab', 'controllers'), 'for the input method it names')
  local second = service:enter(owner, 'grab', { 'keyboardMouse' })
  first:dispose()
  expect.equal(since(), '', 'another holder keeps it active')
  second:dispose()
  expect.equal(since(), 'grab false', 'and the last one to leave ends it')
  local added = service:register(owner, chord('later', 'k'))
  expect.equal(since(), 'listing', 'a registration')
  added:dispose()
  expect.equal(since(), 'listing', 'and its end')
  expect.truthy(service:entered('always', 'hands'), 'the always context is active for every method')
  expect.raises(function()
    service:entered('nowhere' :: any, 'hands')
  end, 'one of the binding contexts')
  session:close()
end)

test('a binding is offered while its owner says so and nothing shadows it', function()
  local answer, asked = false, 0
  local quiet, faulty = chord('quiet', 'b'), chord('faulty', 'c')
  quiet = table.clone(quiet) :: any
  faulty = table.clone(faulty) :: any
  (quiet :: any).offered = function(): boolean
    return answer
  end
  (faulty :: any).offered = function(): boolean
    asked += 1
    error 'a fault'
  end
  local into = seen()
  local session = testing.boot { 'frame', 'bindings' }
  session:use(registrant('test-offered', { chord('plain', 'a'), quiet, faulty, chord('general', 'd') }, into))
  session:use(registrant('test-shadow', { chord('special', 'd', 'selection') }))
  local service, owner = assert(into.service), assert(into.owner)
  local function offered(id: string): boolean
    return service:offered(id, 'keyboardMouse')
  end
  expect.equal(offered 'test-offered.plain', true, 'a binding without an answer always is')
  expect.equal(offered 'test-offered.quiet', false, 'one whose owner has nothing to do is not')
  answer = true
  expect.equal(offered 'test-offered.quiet', true, 'until it has')
  expect.equal(offered 'test-offered.faulty', true, 'a fault offers it')
  offered 'test-offered.faulty'
  expect.equal(asked, 1, 'and is reported once')
  expect.equal(#session.native.events.reported, 1, 'one report')
  table.clear(session.native.events.reported)
  expect.equal(offered 'test-offered.missing', false, 'an unknown binding is not')
  expect.equal(offered 'test-offered.general', true, 'a chord outside a selection')
  local held = service:enter(owner, 'selection', { 'keyboardMouse' })
  expect.equal(offered 'test-offered.general', false, 'a more specific context takes it')
  held:dispose()
  expect.equal(offered 'test-offered.general', true, 'and gives it back')
  session:close()
end)

return test
