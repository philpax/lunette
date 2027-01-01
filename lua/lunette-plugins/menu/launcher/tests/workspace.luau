local testing = require '@testing'
local native = require '@testing/native'
local adapter = require '@lunette-plugin/adapter'
local adoption = require '@lunette-contracts/adoption'
local applications = require '@lunette-contracts/applications'
local menu = require '@lunette-contracts/menu'
local panels = require '@lunette-contracts/panels'
local rules = require '@lunette-contracts/rules'
local workspaces = require '@lunette-contracts/workspaces'

local expect = testing.expect
local test = testing.suite()

local function boot(): testing.Session
  local entries = adapter.define {
    name = 'launcher-applications',
    provides = { applications.capability },
    init = function(context: adapter.Context, _config: {}, publish: adapter.Publisher): ()
      publish:provide(applications.capability, {
        list = function(_self: applications.Service): { applications.Application }
          return {
            { id = 'editor', name = 'Editor', argv = { 'editor' }, categories = {}, terminal = false },
            {
              id = 'game',
              name = 'Game',
              argv = { 'game' },
              categories = {},
              terminal = false,
              directory = '/opt/game',
            },
          }
        end,
        refresh = function(_self: applications.Service): () end,
        onChanged = function(
          _self: applications.Service,
          owner: adapter.Owner,
          _listener: applications.Listener
        ): adapter.Effect
          return context:acquire(owner, function(): () -> ()
            return function() end
          end)
        end,
      })
    end,
  }
  local session = testing.boot {
    'frame',
    'menu',
    'theme',
    'panels',
    'tags',
    'rules',
    'placement',
    'adoption',
    { id = 'workspaces', definition = require('@lunette-plugins/workspace/service').definition },
    { id = 'applications', definition = entries },
    'desktop/launcher',
  }
  local adopter = session:observe(adoption.capability)
  adopter.service:start(adopter.context)
  return session
end

local function launch(session: testing.Session, index: number?): native.Process
  local menus = session:observe(menu.capability).service
  local item = assert(menus:listItems('desktop/launcher')[index or 1])
  local closed = false
  expect.equal(
    menus:invokeItem(item, {
      pose = lovr.math.newMat4():translate(3, 0, 0),
      close = function()
        closed = true
      end,
    }).kind,
    'invoked'
  )
  expect.truthy(closed, 'the menu closes when the application starts')
  return assert(session.native.events.spawned[#session.native.events.spawned])
end

local function exists(service: workspaces.Service, id: workspaces.Id): boolean
  for _, workspace in service:list() do
    if workspace.id == id then
      return true
    end
  end
  return false
end

test('an application starts in the directory it names, or in the home directory', function(): ()
  local session = boot()
  expect.equal(launch(session, 1).directory, '/home/user', 'one that names none')
  expect.equal(launch(session, 2).directory, '/opt/game', 'one that names its own')
  session:close()
end)

test('the first adopted window opens in the workspace where the launcher started it', function()
  local session = boot()
  local ws = session:observe(workspaces.capability).service
  local registry = session:observe(panels.capability).service
  local ruleService = session:observe(rules.capability).service
  local elsewhere = ws:active().id
  local origin = ws:create().id
  assert(ws:activate(origin))
  local process = launch(session)
  assert(ws:activate(elsewhere))
  expect.truthy(exists(ws, origin), 'the launch holds the empty workspace')

  local first = session.native.newWindow(1, 'editor')
  expect.truthy(ruleService:resolve(first).pose, 'a rule query matches the first window without consuming its hold')
  session.native.emit('onWindowOpened', { window = first })
  local firstPanel = assert(registry:forSource(first))
  expect.truthy(ws:memberships(firstPanel)[origin], 'matching by application id carries the launch workspace')
  expect.truthy(firstPanel.hidden, 'the launch workspace is inactive')
  expect.near((firstPanel.pose:getPosition()), 3, 1e-5, 'the launch retains the menu pose')
  local later = session.native.newWindow(2, 'editor', process)
  session.native.emit('onWindowOpened', { window = later })
  expect.truthy(
    ws:memberships(assert(registry:forSource(later)))[elsewhere],
    'a later window joins the active workspace'
  )

  first.dead = true
  registry:update()
  expect.falsy(exists(ws, origin), 'removing the first window collects the workspace after the hold is consumed')
  session:close()
end)

test('a launch joins the active workspace if its original workspace is deleted', function(): ()
  local session = boot()
  local ws = session:observe(workspaces.capability).service
  local registry = session:observe(panels.capability).service
  local elsewhere = ws:active().id
  local origin = ws:create().id
  local process = launch(session)
  assert(ws:delete(origin))
  expect.equal(ws:active().id, elsewhere, 'deletion selects the previous workspace despite the hold')
  local first = session.native.newWindow(1, 'editor', process)
  session.native.emit('onWindowOpened', { window = first })
  local panel = assert(registry:forSource(first))
  expect.truthy(ws:memberships(panel)[elsewhere] and not panel.hidden, 'the window joins the active workspace')
  session:close()
end)

test('an unclaimed launch releases its workspace on expiry, failure, and launcher unload', function()
  local session = boot()
  local ws = session:observe(workspaces.capability).service
  local elsewhere = ws:active().id
  for _, ending in { 'expiry', 'startup failure', 'process exit', 'unload' } do
    local origin = ws:create().id
    assert(ws:activate(origin))
    local process = launch(session)
    assert(ws:activate(elsewhere))
    expect.truthy(exists(ws, origin))
    if ending == 'expiry' then
      session:update(60)
    elseif ending == 'startup failure' then
      session.native.emit('onProcessExited', { process = process, outcome = 'spawnFailed', message = 'not installed' })
    elseif ending == 'process exit' then
      session.native.emit('onProcessExited', { process = process, outcome = 'exited', code = 0 })
    else
      session.instances['desktop/launcher']:disable()
    end
    expect.falsy(exists(ws, origin), ending .. ' releases the hold')
  end
  session:close()
end)

return test
