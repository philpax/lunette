-- Covers the registry that keeps owner-scoped registrations in desktop composition order.
local testing = require '@testing'
local expect = testing.expect
local plugin = require '@lunette-plugin'
local adapter = require '@lunette-plugin/adapter'
local management = require '@lunette-plugin/management'
local composition = require '@lunette-contracts/composition'

local test = testing.suite()

type Registry = {
  read add: (Registry, adapter.Owner, string) -> adapter.Effect,
  read names: (Registry) -> string,
}

local capability = plugin.capability<<Registry>> { name = 'test/ordered', version = 1 }

-- A provider whose service lists registered names in order.
local provider = adapter.define {
  name = 'ordered-provider',
  provides = { capability },
  init = function(context: adapter.Context, _config: {}, publish: adapter.Publisher)
    local registry = plugin.ordered<<string>>(context)
    publish:provide(capability, {
      add = function(_self: Registry, owner: adapter.Owner, name: string): adapter.Effect
        context:checkOwner(owner)
        return registry:add(owner, name)
      end,
      names = function(_self: Registry): string
        local names: { string } = {}
        for _, entry in registry:list() do
          names[#names + 1] = entry.value
        end
        return table.concat(names, ' ')
      end,
    })
  end,
}

-- A consumer that registers its name, and with `child` also registers from a child activation. `seen` receives the
-- service so a test can read the order.
local function registrant(name: string, seen: { Registry? }, child: boolean?): adapter.Definition<{}>
  local inner = adapter.define {
    name = name .. '/child',
    requires = { capability },
    init = function(context: adapter.Context)
      context:require(capability):add(context, name .. '/child')
    end,
  }
  return adapter.define {
    name = name,
    requires = { capability },
    init = function(context: adapter.Context)
      local service = context:require(capability)
      seen[1] = service
      service:add(context, name)
      if child then
        context:child(inner)
      end
    end,
  }
end

test(
  'registrations follow installation order whatever order they register in, and a restart keeps its place',
  function()
    local seen: { Registry? } = {}
    local runtime = adapter.runtime()
    local registry = runtime:use(provider, {})
    local first = runtime:use(registrant('first', seen, true), {})
    local second = runtime:use(registrant('second', seen), {})
    registry:enable()
    second:enable()
    runtime:drain()
    first:enable()
    runtime:drain()
    local service = assert(seen[1])
    expect.equal(service:names(), 'first first/child second', 'the earlier entry and its child come first')
    first:requestReload {}
    runtime:drain()
    expect.equal(service:names(), 'first first/child second', 'the restarted entry returns to its place')
    first:disable()
    runtime:drain()
    expect.equal(service:names(), 'second', "an ended owner's registrations leave")
    runtime:close()
  end
)

test('management orders registrations by composition, and a restored entry keeps its place', function()
  local seen: { Registry? } = {}
  local managed: composition.Service? = nil
  local viewer = adapter.define {
    name = 'ordered-viewer',
    requires = { composition.capability },
    init = function(context: adapter.Context)
      managed = context:require(composition.capability)
    end,
  }
  local running = management.start(plugin.compose({
    { id = 'registry', definition = provider },
    { id = 'early', definition = registrant('early', seen) },
    { id = 'late', definition = registrant('late', seen) },
    { id = 'viewer', definition = viewer },
  }, { { insert = { id = 'inserted', definition = registrant('inserted', seen) }, before = 'late' } }))
  local service = assert(seen[1])
  expect.equal(service:names(), 'early inserted late', 'a patch places its entry by composition order')
  local entries = assert(managed)
  entries:remove 'early'
  expect.equal(service:names(), 'inserted late', 'a removed entry leaves')
  entries:restore 'early'
  expect.equal(service:names(), 'early inserted late', 'a restored entry returns to its composition position')
  running.runtime:close()
end)

return test
