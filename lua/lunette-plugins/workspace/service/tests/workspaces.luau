local testing = require '@testing'
local expect = testing.expect
local contract = require '@lunette-contracts/workspaces'
local panels = require '@lunette-contracts/panels'
local history = require '@lunette-contracts/history'
local ui = require '@lunette-contracts/ui-host'
local tags = require '@lunette-contracts/tags'
local files = require '@lunette-plugins/storage/versioned-file'
local placement = require '@lunette-contracts/placement'
local vocabulary = require '@lunette-contracts/vocabulary'
local entry = require '../'
local test = testing.suite()

local function start(native: testing.Native?, config: entry.Config?, extra: { testing.Entry }?): testing.Session
  local entries: { testing.Entry } = {
    'frame',
    'theme',
    'panels',
    'surfaces',
    'focus',
    'interaction',
    'drops',
    'history',
    'menu',
    'ui-host',
    { id = 'desktop/workspaces', definition = entry.definition, config = config or { names = { 'main', 'web' } } },
  }
  for _, other in extra or {} do
    table.insert(entries, other)
  end
  return testing.boot(entries, { native = native })
end

local function named(ws: contract.Service, name: string): contract.Id
  for _, workspace in ws:list() do
    if workspace.name == name then
      return workspace.id
    end
  end
  error('missing workspace ' .. name)
end

local function present(ws: contract.Service, id: contract.Id): boolean
  for _, workspace in ws:list() do
    if workspace.id == id then
      return true
    end
  end
  return false
end

test('switching workspaces does not change another owner’s visibility', function(): ()
  local session = start()
  local native = session.native
  local ws = session:observe(contract.capability).service
  local registry = session:observe(panels.capability)
  local first = registry.service:fromWindow(registry.context, native.newWindow(1))
  local second = registry.service:fromWindow(registry.context, native.newWindow(2))
  local hiding = first:setHidden(registry.context, true)
  local main, web = named(ws, 'main'), named(ws, 'web')
  expect.equal(ws:active().id, main, 'the first configured workspace starts active')
  expect.truthy(ws:activate(web), 'activation succeeds')
  expect.truthy(first.hidden and second.hidden, 'the workspace left is hidden')
  local other = registry.service:fromWindow(registry.context, native.newWindow(3))
  expect.truthy(ws:memberships(other)[web] and not other.hidden, 'a new window joins the active workspace')
  expect.truthy(ws:activate(main), 'returning succeeds')
  expect.truthy(first.hidden and not second.hidden and other.hidden, 'visibility changes compose')
  session.instances['desktop/workspaces']:disable()
  expect.truthy(first.hidden and not other.hidden, 'unload releases only workspace visibility')
  hiding:dispose()
  session:close()
end)

test('membership and pin changes are undoable but workspace management is not', function(): ()
  local session = start()
  local ws = session:observe(contract.capability).service
  local registry = session:observe(panels.capability)
  local timeline = session:observe(history.capability).service
  local panel = registry.service:fromWindow(registry.context, session.native.newWindow(1))
  local main = ws:active().id
  local blank = ws:create()
  expect.equal(blank.name, nil, 'a new workspace is unnamed')
  local renamed, reason = ws:rename(blank.id, '')
  expect.truthy(not renamed and reason, 'an empty name has a refusal reason')
  renamed, reason = ws:rename(blank.id, 'main')
  expect.truthy(not renamed and reason, 'a duplicate name has a refusal reason')
  expect.truthy(ws:rename(blank.id, 'temporary'), 'a valid rename succeeds')
  expect.equal(#timeline:view().entries, 0, 'management is not undoable')
  expect.truthy(ws:assign(panel, blank.id), 'assign moves a panel')
  expect.equal(ws:members(blank.id)[1], panel, 'the assigned panel is the member')
  expect.truthy(ws:pin(panel), 'pin succeeds')
  expect.truthy(ws:isPinned(panel) and #ws:members(blank.id) == 0, 'pin is not ordinary membership')
  expect.truthy(#ws:pinned() == 1 and ws:pinned()[1] == panel, 'the pinned panels list it')
  ws:activate(main)
  expect.falsy(panel.hidden, 'a pin stays visible')
  ws:unpin(panel)
  expect.truthy(ws:memberships(panel)[main], 'unpin joins the active workspace')
  expect.equal(#ws:pinned(), 0, 'and leaves the pinned panels')
  expect.equal(timeline:undo().kind, 'applied', 'undo unpin')
  expect.truthy(ws:isPinned(panel), 'undo restores pin')
  expect.equal(timeline:undo().kind, 'applied', 'undo pin')
  expect.truthy(ws:memberships(panel)[blank.id] and panel.hidden, 'undo restores membership and visibility')
  expect.equal(timeline:undo().kind, 'applied', 'undo assignment')
  expect.truthy(ws:memberships(panel)[main], 'undo restores original membership')
  expect.equal(timeline:redo().kind, 'applied', 'redo assignment')
  ws:assign(panel, nil)
  expect.truthy(next(ws:memberships(panel)) == nil and panel.hidden, 'an unassigned panel is hidden')
  session:close()
end)

test('a grouped send to a new workspace undoes and redoes together without switching', function(): ()
  local session = start()
  local ws = session:observe(contract.capability).service
  local registry = session:observe(panels.capability)
  local timeline = session:observe(history.capability).service
  local main = ws:active().id
  local left = registry.service:fromWindow(registry.context, session.native.newWindow(31))
  local right = registry.service:fromWindow(registry.context, session.native.newWindow(32))
  local excluded =
    registry.service:fromWindow(registry.context, session.native.newWindow(33), { workspaceExcluded = true })
  expect.falsy(ws:assignMany({ left, excluded }, named(ws, 'web')), 'an excluded member refuses the whole operation')
  expect.truthy(ws:memberships(left)[main], 'validation leaves the other member alone')
  local destination = assert(ws:assignToNew { left, right, left })
  expect.equal(ws:active().id, main, 'the send does not activate the destination')
  expect.equal(#timeline:view().entries, 1, 'one entry records the move')
  expect.equal(#timeline:view().entries[1].changes, 2, 'duplicate input does not record a duplicate change')
  expect.equal(timeline:undo().kind, 'applied', 'an inactive workspace does not refuse its membership undo')
  expect.truthy(ws:memberships(left)[main] and ws:memberships(right)[main], 'both panels return')
  expect.falsy(present(ws, destination.id), 'the empty destination is collected')
  expect.equal(timeline:redo().kind, 'applied', 'redo restores the group move')
  expect.truthy(
    ws:memberships(left)[destination.id] and ws:memberships(right)[destination.id],
    'the original id returns with both members'
  )
  expect.truthy(ws:setPinnedMany({ left, right }, true), 'the group pins together')
  expect.truthy(ws:isPinned(left) and ws:isPinned(right), 'both pins apply')
  expect.equal(timeline:undo().kind, 'applied', 'pinning is one entry')
  expect.truthy(
    ws:memberships(left)[destination.id] and ws:memberships(right)[destination.id],
    'both former memberships return'
  )
  session:close()
end)

test('empty unnamed workspaces are removed after the last panel or hold ends', function(): ()
  local session = start()
  local observed = session:observe(contract.capability)
  local ws = observed.service
  local registry = session:observe(panels.capability)
  local main = ws:active().id
  local unused = ws:create().id
  ws:activate(main)
  expect.falsy(present(ws, unused), 'leaving an empty unnamed workspace removes it')
  local held = ws:create().id
  local reservation = ws:hold(observed.context, held)
  ws:activate(main)
  expect.truthy(present(ws, held), 'a hold keeps an inactive workspace')
  reservation:dispose()
  expect.falsy(present(ws, held), 'releasing the last hold removes it')
  local pinned = ws:create().id
  local window = session.native.newWindow(1)
  local panel = registry.service:fromWindow(registry.context, window)
  ws:pin(panel)
  ws:activate(main)
  expect.falsy(present(ws, pinned), 'a pin does not keep its former workspace alive')
  local open = ws:create().id
  ws:unpin(panel)
  ws:activate(main)
  expect.truthy(present(ws, open), 'a live member keeps its inactive workspace')
  window.dead = true
  panel:update()
  expect.falsy(present(ws, open), 'closing the last member removes the workspace')
  expect.truthy(present(ws, named(ws, 'web')), 'an empty named workspace stays')
  session:close()
end)

test('undo restores the id of an automatically collected workspace', function(): ()
  local session = start()
  local ws = session:observe(contract.capability).service
  local registry = session:observe(panels.capability)
  local timeline = session:observe(history.capability).service
  local main = ws:active().id
  local origin = ws:create().id
  local panel = registry.service:fromWindow(registry.context, session.native.newWindow(17))
  ws:activate(main)
  ws:assign(panel, main)
  expect.falsy(present(ws, origin), 'the move collects the now-empty workspace')
  expect.equal(timeline:undo().kind, 'applied', 'the move is undoable')
  expect.truthy(present(ws, origin) and ws:memberships(panel)[origin], 'the same workspace id returns')
  expect.equal(timeline:redo().kind, 'applied', 'the move is redoable')
  expect.falsy(present(ws, origin), 'redo collects the workspace again')
  session:close()
end)

test('deletion transfers panels to the most recently active survivor', function(): ()
  local session = start()
  local ws = session:observe(contract.capability).service
  local registry = session:observe(panels.capability)
  local main, web = named(ws, 'main'), named(ws, 'web')
  local unused = ws:create().id
  ws:rename(unused, 'unused')
  ws:activate(web)
  ws:activate(main)
  local panel = registry.service:fromWindow(registry.context, session.native.newWindow(3))
  expect.truthy(ws:delete(main), 'delete the active workspace')
  expect.equal(ws:active().id, web, 'the most recently active survivor')
  expect.truthy(ws:memberships(panel)[web] and not panel.hidden, 'the panel moves and remains visible')
  ws:assign(panel, unused)
  ws:delete(unused)
  expect.truthy(ws:memberships(panel)[web], 'deleting an inactive workspace transfers its panels')
  local removed, reason = ws:delete(web)
  expect.truthy(not removed and reason, 'the last workspace cannot be deleted')
  session:close()
end)

test('native workspace hiding is independent of the latest native override', function(): ()
  local session = start()
  local ws = session:observe(contract.capability).service
  local registry = session:observe(panels.capability)
  local native = session.native
  local panel = registry.service:fromWindow(registry.context, native.newWindow(4))
  local exempt = registry.service:fromWindow(registry.context, native.newWindow(5), { workspaceExcluded = true })
  ws:activate(named(ws, 'web'))
  local showing = panel:setHidden(registry.context, false)
  expect.truthy(panel.hidden and not exempt.hidden, 'a show cannot override workspace hiding and opt-out stays outside')
  showing:dispose()
  session:close()
end)

test('toolkit opens move the existing surface and compose with independent hides', function(): ()
  local session = start()
  local ws = session:observe(contract.capability).service
  local host = session:observe(ui.capability)
  local panel =
    host.service:newPanel(host.context, { name = 'Test panel', persistenceKey = 'test-panel', essential = true })
  local exempt = host.service:newPanel(host.context, { name = 'Controls', workspaceExcluded = true })
  local main = ws:active().id
  local web = named(ws, 'web')
  local surface = assert(panel:surface())
  expect.truthy(ws:memberships(surface)[main], 'essential alone still participates')
  ws:activate(web)
  expect.truthy(panel.hidden and not exempt.hidden, 'only the participating panel hides')
  panel:requestOpen()
  expect.truthy(not panel.dead and not panel.hidden and ws:memberships(surface)[web], 'the same panel moves and shows')
  expect.equal(session:observe(history.capability).service:undo().kind, 'empty', 'reopening does not record an entry')
  panel:setVisible(false)
  panel:requestOpen()
  expect.truthy(panel.hidden, 'reopening does not override the owner’s hidden state')
  panel:setVisible(true)
  local all = host.service:hidePanels(host.context)
  expect.truthy(not panel.hidden and exempt.hidden, 'opt-out is independent of essential')
  all:dispose()
  session:close()
end)

test('a provider restart keeps live members, pins, active workspace, and undo', function(): ()
  local session = start()
  local observed = session:observe(contract.capability)
  local ws = observed.service
  local registry = session:observe(panels.capability)
  local story = session:observe(history.capability).service
  local main = ws:active().id
  local blank = ws:create().id
  local panel = registry.service:fromWindow(registry.context, session.native.newWindow(6))
  local pinned = registry.service:fromWindow(registry.context, session.native.newWindow(7))
  ws:pin(pinned)
  ws:activate(main)
  local instance = session.instances['desktop/workspaces']
  instance:disable()
  instance:enable()
  ws = observed.service
  expect.equal(ws:active().id, main, 'the active workspace survives')
  expect.truthy(ws:memberships(panel)[blank] and panel.hidden, 'the live unnamed workspace survives')
  expect.truthy(ws:isPinned(pinned) and not pinned.hidden, 'the pin survives')
  expect.equal(story:undo().kind, 'applied', 'history still resolves the live window')
  expect.truthy(ws:memberships(pinned)[blank], 'undo restores its membership')
  session:close()
end)

test('source reload keeps live windows but ordinary reopen restores only pinning', function(): ()
  local native = testing.native()
  local session = start(native)
  local ws = session:observe(contract.capability).service
  local registry = session:observe(panels.capability)
  local main = ws:active().id
  local blank = ws:create().id
  local window, pinned = native.newWindow(40, 'writer'), native.newWindow(41, 'reader')
  native.events.windows = { window, pinned }
  registry.service:fromWindow(registry.context, window)
  ws:pin(registry.service:fromWindow(registry.context, pinned))
  ws:activate(main)
  session:close()
  session = start(native, { names = { 'ignored' } })
  ws = session:observe(contract.capability).service
  registry = session:observe(panels.capability)
  expect.equal(named(ws, 'main'), main, 'the saved set replaces configuration names')
  expect.truthy(present(ws, blank), 'the returning live window reserves its unnamed workspace')
  local same = registry.service:fromWindow(registry.context, window)
  local samePinned = registry.service:fromWindow(registry.context, pinned)
  expect.truthy(ws:memberships(same)[blank] and ws:isPinned(samePinned), 'window properties survive the new graph')
  window.dead, pinned.dead = true, true
  same:update()
  samePinned:update()
  local fresh = registry.service:fromWindow(registry.context, native.newWindow(42, 'writer'))
  local freshPinned = registry.service:fromWindow(registry.context, native.newWindow(43, 'reader'))
  expect.truthy(
    ws:memberships(fresh)[main] and ws:isPinned(freshPinned),
    'ordinary reopening ignores membership and honours the saved pin'
  )
  session:close()
end)

test('returning mirror and toolkit entries reserve unnamed workspaces at startup', function(): ()
  local native = testing.native()
  local session = start(native)
  local ws = session:observe(contract.capability).service
  local registry = session:observe(panels.capability)
  local host = session:observe(ui.capability)
  local main = ws:active().id
  local blank = ws:create().id
  local monitor = native.newMonitor 'display'
  registry.service:fromMonitor(registry.context, monitor, { workspaceReturns = true })
  host.service:newPanel(host.context, { name = 'Toolkit', persistenceKey = 'toolkit' })
  ws:activate(main)
  session:close()
  session = start(native)
  ws = session:observe(contract.capability).service
  expect.truthy(present(ws, blank), 'the workspace survives before mirrors and toolkit panels return')
  registry = session:observe(panels.capability)
  host = session:observe(ui.capability)
  local restored =
    registry.service:fromMonitor(registry.context, monitor, { workspaceReturns = true, workspaceRestore = true })
  local toolkit =
    host.service:newPanel(host.context, { name = 'Toolkit', persistenceKey = 'toolkit', openReason = 'restore' })
  expect.truthy(ws:memberships(restored)[blank] and restored.hidden, 'the automatic mirror joins its saved workspace')
  expect.truthy(
    ws:memberships(toolkit:surface())[blank] and toolkit.hidden,
    'the automatic toolkit panel joins its saved workspace'
  )
  toolkit:destroy()
  restored:close(registry.context)
  expect.falsy(present(ws, blank), 'explicit closes remove returning reservations')
  session:close()
end)

test('a mirror announced after startup returns to its saved workspace', function(): ()
  local native = testing.native()
  local session = start(native, nil, { 'desktop/monitors' })
  local ws = session:observe(contract.capability).service
  local registry = session:observe(panels.capability).service
  local main = ws:active().id
  local blank = ws:create().id
  local monitor = native.newMonitor 'late display'
  native.events.monitors[monitor.id] = monitor
  native.emit('onMonitorAdded', { monitor = monitor })
  expect.truthy(
    ws:memberships(assert(registry:forSource(monitor)))[blank],
    'the first opening joins the active workspace'
  )
  ws:activate(main)
  session:close()
  table.clear(native.events.monitors)
  session = start(native, nil, { 'desktop/monitors' })
  ws = session:observe(contract.capability).service
  registry = session:observe(panels.capability).service
  local returned = native.newMonitor 'late display'
  native.events.monitors[returned.id] = returned
  native.emit('onMonitorAdded', { monitor = returned })
  local mirror = assert(registry:forSource(returned))
  expect.truthy(ws:memberships(mirror)[blank] and mirror.hidden, 'the late mirror restores saved membership')
  session:close()
end)

test('workspace file errors and newer versions never overwrite the existing bytes', function(): ()
  for _, contents in { 'invalid file', files.render({}, 2), files.render({}, 0), files.render({ workspaces = {} }, 1) } do
    local native = testing.native()
    native.events.files['workspaces.saved'] = contents
    local session = start(native)
    local ws = session:observe(contract.capability).service
    ws:rename(ws:active().id, 'new name')
    expect.equal(native.events.files['workspaces.saved'], contents, 'the file stays untouched')
    expect.equal(native.events.fileWrites['workspaces.saved'], nil, 'no save is attempted')
    session:close()
  end
end)

test('a workspace read error does not permit a write', function(): ()
  local native = testing.native()
  local read = lovr.filesystem.read
  lovr.filesystem.read = function(path: string): (string?, string?)
    if path == '/fixture/workspaces.saved' then
      return nil, 'Permission denied'
    end
    return read(path)
  end
  local session = testing.start { 'frame', 'theme', 'panels', 'desktop/workspaces' }
  local ws = session:observe(contract.capability).service
  expect.equal(ws:active().name, 'main', 'the default workspace is available without the store')
  ws:rename(ws:active().id, 'temporary')
  expect.equal(native.events.fileWrites['workspaces.saved'], nil, 'the read error blocks saves')
  session:close()
end)

test('legacy workspace tags transfer once and other tags stay tags', function(): ()
  local native = testing.native()
  local pose = vocabulary.encodePose(lovr.math.newMat4())
  native.events.saved = string.format(
    [[return { version = 4, entries = {
    { kind = 'window', key = 'editor', slot = 1, pose = %q, tags = { 'web', 'main', 'editing' } },
    { kind = 'window', key = 'reader', slot = 1, pose = %q, tags = { 'web', 'editing' } },
    { kind = 'monitor', key = 'display', slot = 1, pose = %q, tags = {} },
  } }]],
    pose,
    pose,
    pose
  )
  local session = start(native, nil, { 'rules', 'tags', 'desktop/persistence', 'placement' })
  local ws = session:observe(contract.capability).service
  local registry = session:observe(panels.capability)
  local tagService = session:observe(tags.capability).service
  local placer = session:observe(placement.capability)
  local main, web = named(ws, 'main'), named(ws, 'web')
  local editor = placer.service:place(placer.context, { window = native.newWindow(20, 'editor') }).panel
  local reader = placer.service:place(placer.context, { window = native.newWindow(21, 'reader') }).panel
  local mirror =
    registry.service:fromMonitor(registry.context, native.newMonitor 'display', { workspaceRestore = true })
  expect.truthy(
    ws:memberships(editor)[main] and ws:memberships(reader)[web],
    'multiple tags choose the first configured name'
  )
  expect.truthy(ws:memberships(mirror)[main], 'an untagged returning mirror joins the first workspace')
  expect.truthy(tagService:find('editing'):has(reader), 'the unmatched tag survives')
  expect.falsy(tagService:find 'web', 'a migrated tag is not recreated')
  expect.truthy(native.events.saved:find('version = 5', 1, true), 'the migration upgrades the arrangement')
  reader.source.dead = true
  reader:update()
  local nextReader = registry.service:fromWindow(registry.context, native.newWindow(22, 'reader'))
  expect.truthy(ws:memberships(nextReader)[main], 'the next opening defaults to the active workspace')
  session:close()
end)

test('duplicate configured names fail activation and name the option', function(): ()
  local session = start(nil, { names = { 'a', 'a' } })
  local instance = session.instances['desktop/workspaces']
  expect.equal(instance:state(), 'failed', 'the provider refuses duplicate initial names')
  local diagnostic = tostring(testing.diagnostic(session.runtime, instance))
  expect.truthy(diagnostic:find('workspace name a occurs twice', 1, true), 'the diagnostic: ' .. diagnostic)
  expect.equal(#testing.takeReports(), 1, 'the failure is reported')
  session:close()
end)

return test
