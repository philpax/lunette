local testing = require '@testing'
local lunette = require '@lunette'
local arrangement = require '@lunette-contracts/arrangement'
local migration = require '@lunette-contracts/arrangement-migration'
local panelProperties = require '@lunette-contracts/panel-properties'
local panels = require '@lunette-contracts/panels'
local tags = require '@lunette-contracts/tags'
local vocabulary = require '@lunette-contracts/vocabulary'
local format = require '../private/format'

local expect = testing.expect
local test = testing.suite()
local POSE = vocabulary.encodePose(lovr.math.newMat4():translate(1, 2, -3))

local function saved(version: number): string
  local lock = if version == 2 then 'locked = true,' else ''
  local density = if version >= 4 then 'contentWidth = 1280, contentHeight = 720, density = 1600,' else ''
  return string.format(
    [[return { version = %d, entries = {
    { kind = 'window', key = 'terminal', slot = 2, pose = %q, width = 0.8,
      %s %s tags = { 'side', 'project', 'main', 'group' } },
    { kind = 'monitor', key = 'screen-a', slot = 1, pose = %q, %s tags = { 'main', 'project' } },
    { kind = 'monitor', key = 'screen-b', slot = 1, pose = %q, %s tags = {} },
  } }]],
    version,
    POSE,
    lock,
    density,
    POSE,
    lock,
    POSE,
    lock
  )
end

local function start(text: string?, workspaceFile: string?): (testing.Session, testing.Native)
  local native = testing.native()
  native.events.saved = text
  native.events.files['workspaces.saved'] = workspaceFile
  local entries = { 'theme', 'frame', 'panels', 'tags', 'rules', 'drops', 'desktop/persistence' }
  if workspaceFile then
    table.insert(entries, 'desktop/workspaces')
  end
  return testing.boot(entries, { native = native }), native
end

local function savedEntry(text: string, key: string, slot: number): format.Entry
  local loaded = format.read(text)
  assert(loaded.kind == 'arrangement')
  for _, entry in loaded.file.entries do
    if entry.key == key and entry.slot == slot then
      return entry
    end
  end
  error(`no entry for {key} slot {slot}`)
end

for _, workspaceFile in { false, 'unreadable workspace store' } do
  local condition = if workspaceFile then 'the workspace store is unreadable' else 'the workspace provider is absent'
  test(`drops save placement and preserve held tags when {condition}`, function(): ()
    local session, native = start(saved(4), if workspaceFile then workspaceFile else nil)
    local observed = session:observe(panels.capability)
    local panelService, owner = assert(observed.service), assert(observed.context)
    local observedTags = session:observe(tags.capability)
    local tagService, tagOwner = assert(observedTags.service), assert(observedTags.context)
    panelService:fromWindow(owner, native.newWindow(1, 'terminal'))
    local window = panelService:fromWindow(owner, native.newWindow(2, 'terminal'))
    local mirror = panelService:fromMonitor(owner, native.newMonitor 'screen-a')
    expect.equal(tagService:find 'main', nil, 'the saved workspace tags stay withheld')
    expect.equal(tagService:find 'project', nil, 'the saved general tags also stay withheld')
    tagService:hold(tagOwner, { name = 'live' }):add(tagOwner, mirror)
    local windowPose = lovr.math.newMat4():translate(3, 2, -3)
    local mirrorPose = lovr.math.newMat4():translate(4, 2, -3)
    window:setPose(windowPose)
    mirror:setPose(mirrorPose)
    session:drop(window)
    session:drop(mirror)
    expect.truthy(mirror:destroy(owner), 'the mirror closes before the flush')
    session:update()
    expect.equal(native.events.writes, 1, 'both drops save in one flush')
    expect.equal(native.events.files['workspaces.saved'], workspaceFile or nil, 'the workspace store is untouched')
    local pending = assert(native.events.saved)
    expect.equal(
      format.pendingMigration(format.read(pending).file),
      true,
      'the saved moves do not mark migration complete'
    )
    expect.equal(savedEntry(pending, 'terminal', 2).pose, vocabulary.encodePose(windowPose), 'the live window moves')
    expect.equal(savedEntry(pending, 'screen-a', 1).pose, vocabulary.encodePose(mirrorPose), 'the closed mirror moves')
    session:close()

    local restarted, recovered = start(pending)
    local registry = restarted:observe(panels.capability)
    local returning = registry.service:fromMonitor(registry.context, recovered.newMonitor 'screen-a')
    local recoveredTags = assert(restarted:observe(tags.capability).service)
    expect.equal(recoveredTags:find 'main', nil, 'a restart still withholds legacy tags')
    expect.truthy(recoveredTags:find('live'):has(returning), 'new general tags persist independently of legacy tags')
    local bridge = assert(restarted:observe(migration.capability).service)
    expect.equal(
      bridge:migrate({ 'main', 'side', 'live' }, function(entries: { migration.LegacyEntry }): (boolean, string?)
        local byKey: { [string]: migration.LegacyEntry } = {}
        for _, entry in entries do
          byKey[entry.key] = entry
        end
        expect.equal(#entries, 3, 'only original legacy entries are passed to migration')
        expect.equal(byKey.terminal.slot, 2, 'a new window slot is not imported')
        expect.equal(
          table.concat(byKey.terminal.tags, ','),
          'side,project,main,group',
          'the live window keeps its tags'
        )
        expect.equal(table.concat(byKey['screen-a'].tags, ','), 'main,project', 'the dropped mirror keeps its tags')
        expect.equal(#byKey['screen-b'].tags, 0, 'the absent untagged mirror remains eligible for migration')
        return true, nil
      end),
      true,
      'the saved file can migrate after restart'
    )
    local migrated = assert(recovered.events.saved)
    expect.equal(format.read(migrated).version, 5, 'the current format is written')
    expect.equal(format.pendingMigration(format.read(migrated).file), false, 'migration is complete')
    expect.equal(savedEntry(migrated, 'terminal', 2).pose, vocabulary.encodePose(windowPose), 'the moved pose survives')
    expect.truthy(recoveredTags:find('project'):has(returning), 'held general tags restore after migration')
    expect.truthy(recoveredTags:find('live'):has(returning), 'a new general tag does not turn into membership')
    expect.equal(recoveredTags:find 'main', nil, 'workspace tags are never restored')
    restarted:close()
  end)
end

for version = 1, 4 do
  test(`version {version} migrates only workspace tags and preserves the arrangement`, function()
    local text = saved(version)
    local session, native = start(text)
    local bridge = assert(session:observe(migration.capability).service)
    local service = assert(session:observe(arrangement.capability).service)
    expect.equal(service:save(), true, 'a normal save writes the migration-pending format')
    local pending = assert(native.events.saved)
    expect.equal(format.pendingMigration(format.read(pending).file), true, 'the saved file still needs migration')
    local calls = 0
    local function persist(entries: { migration.LegacyEntry }): (boolean, string?)
      calls += 1
      expect.equal(native.events.saved, pending, 'the pending arrangement stays in place during the workspace write')
      expect.equal(#entries, 3, 'all saved entries are included without requiring live panels')
      expect.equal(entries[1].kind, 'window', 'the window kind')
      expect.equal(entries[1].key, 'terminal', 'the window key')
      expect.equal(entries[1].slot, 2, 'the window slot')
      expect.equal(table.concat(entries[1].tags, ','), 'side,project,main,group', 'the original window tags')
      expect.equal(entries[2].kind, 'monitor', 'the mirror kind')
      expect.equal(table.concat(entries[2].tags, ','), 'main,project', 'the original mirror tags')
      expect.equal(#entries[3].tags, 0, 'an untagged mirror is included')
      table.clear(entries[1].tags)
      return true, nil
    end
    expect.equal(bridge:migrate({ 'main', 'side' }, persist), true, 'migration commits')
    local loaded = format.read(native.events.saved)
    expect.equal(loaded.version, 5, 'old readers and writers reject the new version')
    expect.equal(#loaded.file.entries, 3, 'the entries survive')
    local window = loaded.file.entries[1]
    expect.equal(window.pose, POSE, 'the pose survives')
    expect.equal(window.width, 0.8, 'the width survives')
    expect.equal(window.density, if version == 4 then 1600 else nil, 'the density survives')
    expect.equal(table.concat(window.tags, ','), 'project,group', 'unrelated window tags keep their order')
    expect.equal(table.concat(loaded.file.entries[2].tags, ','), 'project', 'the mirror keeps its unrelated tag')
    expect.equal(#loaded.file.entries[3].tags, 0, 'the other mirror remains untagged')
    expect.equal(bridge:migrate({ 'main', 'side' }, persist), true, 'a second request is a no-op')
    expect.equal(calls, 1, 'the workspace store is called once')
    expect.equal(native.events.writes, 2, 'the ordinary save and the migration each write once')
    session:close()
  end)
end

test('migration includes a queued move even if the panel closes before the flush', function(): ()
  local session, native = start(saved(4))
  local registry = session:observe(panels.capability)
  local mirror = registry.service:fromMonitor(registry.context, native.newMonitor 'screen-a')
  local pose = lovr.math.newMat4():translate(5, 2, -3)
  mirror:setPose(pose)
  session:drop(mirror)
  expect.truthy(mirror:destroy(registry.context), 'the mirror closes before migration')
  local bridge = assert(session:observe(migration.capability).service)
  expect.equal(
    bridge:migrate({ 'main' }, function(_entries: { migration.LegacyEntry }): (boolean, string?)
      return true, nil
    end),
    true,
    'the migration commits ahead of the queued save'
  )
  session:update()
  expect.equal(native.events.writes, 1, 'migration consumes the pending save')
  local entry = savedEntry(assert(native.events.saved), 'screen-a', 1)
  expect.equal(entry.pose, vocabulary.encodePose(pose), 'the saved pose includes the queued move')
  expect.equal(table.concat(entry.tags, ','), 'project', 'the queued move keeps the migrated general tags')
  session:close()
end)

test('a failed store write and an arrangement write failure both allow retry', function()
  local text = saved(4)
  local session, native = start(text)
  local bridge = assert(session:observe(migration.capability).service)
  local calls = 0
  local function persist(entries: { migration.LegacyEntry }): (boolean, string?)
    calls += 1
    expect.equal(table.concat(entries[1].tags, ','), 'side,project,main,group', 'every retry gets the original tags')
    if calls == 1 then
      return false, 'workspace write refused'
    end
    return true, nil
  end
  local migrated, message = bridge:migrate({ 'main', 'side' }, persist)
  expect.equal(migrated, false, 'a failed workspace write refuses migration')
  expect.equal(message, 'workspace write refused', 'the error is returned')
  expect.equal(native.events.writes, 0, 'the arrangement write does not start')
  native.events.saveFailure = 'arrangement write refused'
  migrated, message = bridge:migrate({ 'main', 'side' }, persist)
  expect.equal(migrated, false, 'an arrangement write failure refuses migration')
  expect.truthy(message and message:find('arrangement write refused', 1, true), tostring(message))
  expect.equal(native.events.saved, text, 'the legacy bytes survive the failed writes')
  expect.truthy(message:find('keep both files', 1, true), 'the failure explains how to retry')
  session:close()

  local restarted = start(native.events.saved)
  bridge = assert(restarted:observe(migration.capability).service)
  expect.equal(bridge:migrate({ 'main', 'side' }, persist), true, 'retry commits after restart')
  expect.equal(calls, 3, 'the workspace store sees each attempt')
  restarted:close()
end)

test('a flush failure after replacement leaves migration safe to retry', function()
  local session, native = start(saved(4))
  local observed = session:observe(migration.capability)
  local bridge, owner = assert(observed.service), assert(observed.context)
  local realSave = lunette.saveFile
  local injected = owner:effect(function(): () -> ()
    lunette.saveFile = function(directory: string, file: string, text: string): ()
      realSave(directory, file, text)
      error('directory flush refused', 0)
    end
    return function(): ()
      lunette.saveFile = realSave
    end
  end)
  local calls = 0
  local function persist(entries: { migration.LegacyEntry }): (boolean, string?)
    calls += 1
    expect.equal(table.concat(entries[1].tags, ','), 'side,project,main,group', 'the original snapshot is retained')
    return true, nil
  end
  expect.equal(bridge:migrate({ 'main', 'side' }, persist), false, 'replacement is not yet confirmed durable')
  expect.equal(format.read(native.events.saved).version, 5, 'the replacement is visible on disk')
  injected:dispose()
  expect.equal(bridge:migrate({ 'main', 'side' }, persist), true, 'retry confirms durability')
  expect.equal(calls, 2, 'the workspace store sees the original snapshot twice')
  session:close()
end)

local function mustNotPersist(_entries: { migration.LegacyEntry }): (boolean, string?)
  error 'unexpected workspace store call'
end

test('missing and already migrated arrangements do not call the workspace store', function()
  for _, text in { false, saved(5) } do
    local session, native = start(if text then text else nil)
    local bridge = assert(session:observe(migration.capability).service)
    expect.equal(bridge:migrate({ 'main' }, mustNotPersist), true, 'nothing needs migration')
    expect.equal(native.events.writes, 0, 'a no-op makes no write')
    session:close()
  end
end)

test('older readers and writers leave a pending and a completed arrangement alone', function(): ()
  local source, fixture = start(saved(4))
  expect.equal(assert(source:observe(arrangement.capability).service):save(), true, 'the pending arrangement saves')
  local pending = assert(fixture.events.saved)
  local bridge = assert(source:observe(migration.capability).service)
  expect.equal(
    bridge:migrate({ 'main' }, function(_entries: { migration.LegacyEntry }): (boolean, string?)
      return true, nil
    end),
    true,
    'the completed arrangement saves'
  )
  local completed = assert(fixture.events.saved)
  source:close()

  local version = format.VERSION
  local ok, failure = pcall(function(): ()
    for reader = 1, 4 do
      format.VERSION = reader
      for _, newer in { completed, pending } do
        expect.equal(format.read(newer).kind, 'fromTheFuture', `the version {reader} reader rejects the file`)
        local session, native = start(newer)
        local service = assert(session:observe(arrangement.capability).service)
        expect.equal(service:save(), false, `the version {reader} writer refuses to save`)
        expect.equal(native.events.saved, newer, 'the original bytes survive')
        expect.equal(native.events.writes, 0, 'no save is attempted')
        session:close()
      end
    end
  end)
  format.VERSION = version
  if not ok then
    error(failure, 0)
  end
end)

test('unreadable arrangements and newer versions block migration and saves', function()
  for _, text in
    {
      'return {',
      'return { version = 6, entries = {} }',
      'return { version = 4, entries = { false } }',
      string.format(
        [[return { version = 5, entries = {
        { kind = 'monitor', key = 'display', slot = 1, pose = %q, tags = {}, legacyTags = { true } },
      } }]],
        POSE
      ),
    }
  do
    local session, native = start(text)
    local bridge = assert(session:observe(migration.capability).service)
    local service = assert(session:observe(arrangement.capability).service)
    expect.equal(bridge:migrate({ 'main' }, mustNotPersist), false, 'migration refuses the entire file')
    expect.equal(service:save(), false, 'the save is refused')
    expect.equal(native.events.saved, text, 'the original bytes remain')
    expect.equal(native.events.writes, 0, 'nothing is written')
    session:close()
  end
end)

test('a read error is not treated as a missing arrangement', function()
  local native = testing.native()
  local read = lovr.filesystem.read
  lovr.filesystem.read = function(path: string): (string?, string?)
    if path == '/fixture/arrangement.state' then
      return nil, 'Permission denied'
    end
    return read(path)
  end
  local session = testing.start { 'theme', 'frame', 'panels', 'tags', 'rules', 'drops', 'desktop/persistence' }
  local bridge = assert(session:observe(migration.capability).service)
  local ok, message = bridge:migrate({ 'main' }, mustNotPersist)
  expect.equal(ok, false, 'migration refuses the read error')
  expect.truthy(message and message:find('Permission denied', 1, true), tostring(message))
  expect.equal(native.events.writes, 0, 'the arrangement is not replaced')
  session:close()
end)

test('live mirror tags wait for migration, then only unrelated tags restore', function()
  local session, native = start(saved(4))
  local bridge = assert(session:observe(migration.capability).service)
  local observed = session:observe(panels.capability)
  local panelService, owner = assert(observed.service), assert(observed.context)
  local tagService = assert(session:observe(tags.capability).service)
  local mirror = panelService:fromMonitor(owner, native.newMonitor 'screen-a')
  expect.equal(tagService:find 'main', nil, 'the legacy workspace tag is not applied')
  expect.equal(tagService:find 'project', nil, 'legacy tags wait for migration')
  expect.equal(
    bridge:migrate({ 'main' }, function(_entries: { migration.LegacyEntry }): (boolean, string?)
      return true, nil
    end),
    true,
    'the migration commits'
  )
  local project = tagService:find 'project'
  expect.truthy(project and project:has(mirror), 'the unrelated tag is restored to the live mirror')
  expect.equal(tagService:find 'main', nil, 'the removed tag is never applied')
  session:close()
end)

test('the bridge uses the arrangement slots for windows and mirrors', function()
  local session, native = start(nil)
  local bridge = assert(session:observe(migration.capability).service)
  local service = assert(session:observe(arrangement.capability).service)
  local observed = session:observe(panels.capability)
  local panelService, owner = assert(observed.service), assert(observed.context)
  local monitor = native.newMonitor 'screen-a'
  local live = {
    panelService:fromWindow(owner, native.newWindow(1, 'terminal')),
    panelService:fromWindow(owner, native.newWindow(2, 'terminal')),
    panelService:fromMonitor(owner, monitor),
    panelService:fromMonitor(owner, monitor),
  }
  local expected = {}
  for index, panel in live do
    local id = assert(bridge:panelId(panel))
    expect.equal(id.slot, if index % 2 == 0 then 2 else 1, 'the ordinal for the identity')
    expected[panelProperties.encodeId(id)] = true
  end
  expect.equal(service:save(), true, 'the arrangement is saved')
  local loaded = format.read(native.events.saved)
  for _, entry in loaded.file.entries do
    local id: panelProperties.PanelId = if entry.kind == 'window'
      then { kind = 'window', appId = entry.key, slot = entry.slot }
      else { kind = 'monitor', key = entry.key, slot = entry.slot }
    local key = panelProperties.encodeId(id)
    expect.equal(expected[key], true, 'the saved identity matches the bridge')
    expected[key] = nil
  end
  expect.equal(next(expected), nil, 'every reported identity is present')
  session:close()
end)

return test
