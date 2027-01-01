local testing = require '@testing'
local expect = testing.expect
local plugin = require '@lunette-plugin'
local adapter = require '@lunette-plugin/adapter'
local layoutsContract = require '@lunette-contracts/layouts'
local placementContract = require '@lunette-contracts/placement'
local panelsContract = require '@lunette-contracts/panels'
local tagsContract = require '@lunette-contracts/tags'
local builtinEntries = require '@testing/builtin-entries'
local workspacesContract = require '@lunette-contracts/workspaces'

type Probe = {
  owner: adapter.Context,
  layouts: layoutsContract.Service,
  placement: placementContract.Service,
}

local test = testing.suite()

local MISSING = 'desktop/arrange: later is not a registered layout; the registered layouts are arc'

test('a layout that is not registered is logged once, and the consumer arranges once it registers', function()
  local session = testing.boot {
    'frame',
    'drops',
    'theme',
    'panels',
    'tags',
    'rules',
    'placement',
    'layouts',
    'layout/arc',
    {
      id = 'desktop/arrange',
      definition = require('../').definition,
      config = { layout = 'later' },
    },
  }
  local native = session.native
  local probe: Probe = {}
  session:use(adapter.define {
    name = 'arrange-test',
    requires = { layoutsContract.capability, placementContract.capability },
    init = function(context: adapter.Context)
      probe.owner = context
      probe.layouts = context:require(layoutsContract.capability)
      probe.placement = context:require(placementContract.capability)
    end,
  })
  probe.placement:place(probe.owner, { window = native.newWindow(1), defaults = { tags = { 'main' } } })
  session:update()
  session:update()
  local warnings = 0
  for _, log in ipairs(native.events.logs) do
    if log[1]:find(MISSING, 1, true) then
      warnings += 1
    end
  end
  expect.equal(warnings, 1, 'the logs of the missing layout')

  local arranged = 0
  probe.layouts:register(probe.owner, {
    name = 'later',
    apply = function(panels: { layoutsContract.Panel })
      arranged = #panels
    end,
  })
  expect.equal(arranged, 1, 'the panels arranged once the layout registers')
  session:close()
end)

test(
  'a window in several tags is arranged by the first selected tag, and a window in no tag is arranged last',
  function()
    local session = testing.boot {
      'frame',
      'drops',
      'theme',
      'panels',
      'tags',
      'rules',
      'placement',
      'layouts',
      'adoption',
      {
        id = 'desktop/rules',
        definition = builtinEntries['desktop/rules'],
        config = {
          rules = {
            { match = { appId = 'plain' }, properties = { tags = { 'main' } } },
            { match = { appId = 'mail' }, properties = { tags = { 'main', 'mail' } } },
          },
        },
      },
      'desktop/adoption',
      { id = 'desktop/arrange', definition = require('../').definition, config = { layout = 'line' } },
    }
    local native = session.native
    local panels = session:observe(panelsContract.capability).service
    local tags = session:observe(tagsContract.capability)
    local layouts = session:observe(layoutsContract.capability)
    local main = tags.service:hold(tags.context, { name = 'main' })
    main:setSelected(tags.context, true)
    -- The layout places its panels one metre apart along x.
    layouts.service:register(layouts.context, {
      name = 'line',
      apply = function(members: { layoutsContract.Panel })
        for index, panel in ipairs(members) do
          panel:setPose(lovr.math.newMat4():translate(index, 0, 0))
        end
      end,
    })
    native.events.windows =
      { native.newWindow(83, 'plain'), native.newWindow(84, 'mail'), native.newWindow(85, 'loose') }
    for _, window in native.events.windows do
      native.emit('onWindowOpened', { window = window })
    end
    local mail = assert(tags.service:find 'mail')
    local panel = assert(panels:forSource(native.events.windows[2]))
    local loose = assert(panels:forSource(native.events.windows[3]))
    local function x(target: panelsContract.Panel): number
      return (target.pose:getPosition())
    end
    expect.near(x(panel), 2, 1e-5, 'the selected tag arranges it')
    expect.near(x(loose), 1, 1e-5, 'a window in no tag is arranged on its own')
    mail:setSelected(tags.context, true)
    main:setSelected(tags.context, false)
    expect.near(x(panel), 1, 1e-5, 'the other tag arranges it')
    session:close()
  end
)

test('workspaces arrange separately and only the active group includes pinned windows', function()
  local session = testing.boot {
    'frame',
    'drops',
    'theme',
    'panels',
    'tags',
    'rules',
    'placement',
    'layouts',
    {
      id = 'workspaces',
      definition = require('@lunette-plugins/workspace/service').definition,
      config = { names = { 'one', 'two' } },
    },
    {
      id = 'desktop/arrange',
      definition = require('../').definition,
      config = { layout = 'line', tags = { 'included' } },
    },
  }
  local ws = session:observe(workspacesContract.capability).service
  local placement = session:observe(placementContract.capability)
  local layouts = session:observe(layoutsContract.capability)
  local active = ws:active().id
  local other: workspacesContract.Id?
  for _, workspace in ws:list() do
    if workspace.id ~= active then
      other = workspace.id
      break
    end
  end
  assert(other)
  local groups: { [number]: string } = {}
  layouts.service:register(layouts.context, {
    name = 'line',
    apply = function(members: { layoutsContract.Panel }): ()
      local ids: { number } = {}
      for _, member in members do
        ids[#ids + 1] = (member :: panelsContract.WindowPanel).source.id
      end
      local group = table.concat(ids, ',')
      for _, id in ids do
        groups[id] = group
      end
    end,
  })
  local function placed(id: number, tag: string, saved: boolean?): panelsContract.WindowPanel
    local window = session.native.newWindow(id)
    if saved then
      window:setProperty('lunette.pose', 'saved')
    end
    return placement.service:place(placement.context, { window = window, defaults = { tags = { tag } } }).panel
  end
  placed(1, 'included')
  local pinned = placed(2, 'included')
  assert(ws:pin(pinned))
  local moved = placed(3, 'included')
  table.clear(groups)
  assert(ws:assign(moved, other))
  expect.equal(groups[3], '3', 'an inactive workspace still has its own layout')
  placed(4, 'different')
  local scratchpad = placed(5, 'included')
  assert(ws:assign(scratchpad, nil))
  local dropped = placed(6, 'included')
  session:drop(dropped)
  placed(7, 'included', true)
  table.clear(groups)
  assert(ws:activate(other))
  expect.equal(groups[1], '1', 'the former active workspace is arranged on its own')
  expect.equal(groups[2], '2,3', 'the pinned window is arranged in the new active workspace')
  expect.equal(groups[3], '2,3', 'the new active workspace includes its own windows')
  expect.equal(groups[4], nil, 'tags still restrict candidates')
  expect.equal(groups[5], nil, 'windows without membership are not arranged')
  expect.equal(groups[6], nil, 'dropped windows are not rearranged')
  expect.equal(groups[7], nil, 'saved poses are not rearranged')
  session:close()
end)

return test
