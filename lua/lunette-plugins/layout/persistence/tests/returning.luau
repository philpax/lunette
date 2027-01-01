-- Covers windows that an application opens again, which their titles recognise.
local testing = require '@testing'
local panels = require '@lunette-contracts/panels'
local returningWindows = require '@lunette-contracts/returning-windows'
local vocabulary = require '@lunette-contracts/vocabulary'
local workspaces = require '@lunette-contracts/workspaces'
local format = require '../private/format'
local titles = require '../private/titles'
local expect = testing.expect
local test = testing.suite()

local ENTRIES = { 'theme', 'frame', 'panels', 'tags', 'rules', 'drops', 'desktop/persistence' }
local BLANK = 'Mozilla Firefox'

type Desk = {
  session: testing.Session,
  native: testing.Native,
  open: (id: number, title: string, x: number?, options: panels.Options?) -> panels.WindowPanel,
  close: (panels.WindowPanel) -> (),
  saved: () -> { format.Entry },
}

local function titled(page: string): string
  return page .. ' — Mozilla Firefox'
end

local function start(from: testing.Native?, withWorkspaces: boolean?): Desk
  local native = testing.native()
  if from then
    native.events.saved = from.events.saved
    for name, text in from.events.files do
      native.events.files[name] = text
    end
  end
  local entries: { testing.Entry } = table.clone(ENTRIES)
  if withWorkspaces then
    table.insert(entries, 'desktop/workspaces')
  end
  local session = testing.boot(entries, { native = native })
  local observed = session:observe(panels.capability)
  local registry, owner = assert(observed.service), assert(observed.context)
  return {
    session = session,
    native = native,
    open = function(id: number, title: string, x: number?, options: panels.Options?): panels.WindowPanel
      local window = native.newWindow(id, 'firefox')
      window.title = title
      local settings: { [string]: any } = table.clone((options or {}) :: any)
      settings.pose = lovr.math.newMat4():translate(x or 0, 0, -2)
      return registry:fromWindow(owner, window, settings :: any)
    end,
    close = function(panel: panels.WindowPanel): ()
      (panel.source :: any).dead = true
      panel:update()
    end,
    saved = function(): { format.Entry }
      local loaded = format.read(assert(native.events.saved))
      assert(loaded.kind == 'arrangement')
      return loaded.file.entries
    end,
  }
end

local function retitle(panel: panels.WindowPanel, title: string): ()
  (panel.source :: any).title = title
end

local function x(panel: panels.WindowPanel): number
  return (panel.pose:getPosition())
end

local function close(desk: Desk): testing.Native
  desk.session:quit()
  desk.session:close()
  return desk.native
end

-- A desk whose application had three windows open as lunette quit.
local function previous(withWorkspaces: boolean?): testing.Native
  local desk = start(nil, withWorkspaces)
  desk.open(1, titled 'News', 1)
  desk.open(2, titled 'Mail', 2)
  desk.open(3, titled 'Maps', 3)
  return close(desk)
end

test('windows that open in another order go to their own places once their titles appear', function(): ()
  local desk = start(previous())
  local first, second, third = desk.open(11, BLANK), desk.open(12, BLANK), desk.open(13, BLANK)
  desk.session:update()
  retitle(first, titled 'Maps')
  desk.session:update()
  retitle(second, titled 'News')
  retitle(third, titled 'Mail')
  desk.session:update()
  expect.near(x(first), 3, 1e-5, 'the first window')
  expect.near(x(second), 1, 1e-5, 'the second window')
  expect.near(x(third), 2, 1e-5, 'the third window')
  local slots: { [number]: boolean } = {}
  for _, entry in desk.saved() do
    expect.falsy(slots[entry.slot], 'every window has its own slot')
    slots[entry.slot] = true
  end
  expect.equal(#desk.saved(), 3, 'and no entry is lost')
  desk.session:close()
end)

test('a window with an unknown title keeps the place it opened in', function(): ()
  local desk = start(previous())
  local unknown = desk.open(11, titled 'Weather', 7)
  desk.session:update()
  expect.near(x(unknown), 7, 1e-5, 'no saved window has the title')
  desk.session:close()
end)

test('a window is not moved after the user placed it or after it has been open for a while', function(): ()
  local desk = start(previous())
  local placed, late = desk.open(11, BLANK, 7), desk.open(12, BLANK, 8)
  desk.session:drop(placed)
  desk.session:update()
  retitle(placed, titled 'Mail')
  desk.session:update()
  expect.near(x(placed), 7, 1e-5, 'the user placed it')
  desk.session:update(31)
  retitle(late, titled 'News')
  desk.session:update()
  expect.near(x(late), 8, 1e-5, 'it has been open for a while')
  desk.session:close()
end)

test('a quit before the windows are recognised keeps the saved entries', function(): ()
  local desk = start(previous())
  desk.open(11, BLANK, 7)
  desk.session:update()
  local again = start(close(desk))
  local window = again.open(21, titled 'News')
  again.session:update()
  expect.near(x(window), 1, 1e-5, 'the saved place survives')
  again.session:close()
end)

test('another page is saved within a while, but not the title of a page that loads', function(): ()
  local desk = start()
  local panel = desk.open(1, titled 'News')
  desk.session:update(31)
  local function title(): string?
    return assert(desk.saved()[1]).title
  end
  expect.equal(title(), titles.fingerprint(titled 'News', 'firefox'), 'the window is saved once it has settled')
  retitle(panel, titled 'Sport')
  desk.session:update(31)
  expect.equal(title(), titles.fingerprint(titled 'Sport', 'firefox'), 'no drop or quit is needed')
  retitle(panel, BLANK)
  desk.session:update(31)
  expect.equal(title(), titles.fingerprint(titled 'Sport', 'firefox'), 'a loading page is no news')
  desk.session:close()
end)

test('an application that restarts gets its windows back, but not one that closed on its own', function(): ()
  local desk = start()
  local process = desk.native.newProcess(100)
  local function open(id: number, title: string, at: number): panels.WindowPanel
    local panel = desk.open(id, title, at);
    (panel.source :: any).process = process
    return panel
  end
  local alone, news, mail = open(1, titled 'Maps', 3), open(2, titled 'News', 1), open(3, titled 'Mail', 2)
  desk.session:update(31)
  desk.close(alone)
  desk.session:update(11)
  desk.close(news)
  desk.close(mail)
  process = desk.native.newProcess(101)
  local maps, returned = open(4, titled 'Maps', 8), open(5, titled 'Mail', 9)
  desk.session:update()
  expect.near(x(returned), 2, 1e-5, 'a window that closed with its application comes back')
  expect.near(x(maps), 8, 1e-5, 'a window that the user closed does not')
  desk.session:close()
end)

test('a launched window stays until its application opens another', function(): ()
  local desk = start(previous())
  local launched = desk.open(11, titled 'Mail', 7, { workspaceTarget = 'w1' })
  desk.session:update()
  expect.near(x(launched), 7, 1e-5, 'it opens where it was launched')
  desk.open(12, titled 'News', 8)
  desk.session:update()
  expect.near(x(launched), 2, 1e-5, 'the application opens its windows again')
  desk.session:close()
end)

test('a recognised window returns to its workspace, which comes back when it is unnamed', function(): ()
  local before = start(nil, true)
  local ws = before.session:observe(workspaces.capability).service
  local main = ws:active().id
  local news, mail = before.open(1, titled 'News', 1), before.open(2, titled 'Mail', 2)
  local unnamed = assert(ws:assignToNew { news })
  expect.truthy(ws:pin(mail), 'the other window is pinned')
  local desk = start(close(before), true)
  ws = desk.session:observe(workspaces.capability).service
  local first, second = desk.open(11, BLANK), desk.open(12, BLANK)
  desk.session:update()
  retitle(first, titled 'Mail')
  retitle(second, titled 'News')
  desk.session:update()
  expect.truthy(ws:isPinned(first), 'the pin follows its window')
  expect.falsy(ws:isPinned(second), 'and leaves the window that opened in its slot')
  expect.truthy(ws:memberships(second)[unnamed.id], 'the unnamed workspace is back')
  expect.truthy(second.hidden, 'and is not active')
  expect.equal(ws:active().id, main, 'the active workspace stays')
  desk.session:close()
end)

test('a window that the user moved to a workspace stays, and a deleted workspace does not come back', function(): ()
  local before = start(nil, true)
  local ws = before.session:observe(workspaces.capability).service
  local news, mail = before.open(1, titled 'News', 1), before.open(2, titled 'Mail', 2)
  local kept, deleted = assert(ws:assignToNew { news }), assert(ws:assignToNew { mail })
  before.session:quit()
  local desk = start(before.native, true)
  before.session:close()
  ws = desk.session:observe(workspaces.capability).service
  local first, second = desk.open(11, BLANK), desk.open(12, BLANK)
  desk.session:update()
  local chosen = assert(ws:assignToNew { first })
  retitle(first, titled 'News')
  desk.session:update()
  expect.truthy(ws:memberships(first)[chosen.id], 'the user chose a workspace')
  expect.falsy(ws:memberships(first)[kept.id], 'so the saved one does not apply')
  ws:rename(chosen.id, 'chosen')
  expect.truthy(ws:active().id ~= deleted.id, 'the second workspace is empty')
  retitle(second, titled 'Mail')
  desk.session:update()
  expect.truthy(ws:memberships(second)[deleted.id], 'an emptied workspace comes back')
  expect.truthy(ws:delete(deleted.id), 'the user deletes it')
  desk.close(second)
  local last = desk.open(13, titled 'Mail')
  desk.session:update()
  expect.falsy(ws:memberships(last)[deleted.id], 'a deleted workspace stays deleted')
  desk.session:close()
end)

test('listeners hear about the recognised window and the window it displaced', function(): ()
  local desk = start(previous())
  local observed = desk.session:observe(returningWindows.capability)
  local changes: { returningWindows.Change } = {}
  assert(observed.service):onChanged(assert(observed.context), {
    run = function(change: returningWindows.Change): ()
      table.insert(changes, change)
    end,
  })
  local first, second = desk.open(11, BLANK), desk.open(12, BLANK)
  desk.session:update()
  retitle(first, titled 'Mail')
  desk.session:update()
  expect.equal(#changes, 2, 'both slots changed')
  expect.truthy(changes[1].panel == second and not changes[1].recognised, 'the displaced window')
  expect.truthy(changes[2].panel == first and changes[2].recognised, 'the recognised window')
  desk.session:close()
end)

test('a slot survives a source reload through the window', function(): ()
  local desk = start()
  local first, second = desk.open(1, titled 'News', 1), desk.open(2, titled 'Mail', 2)
  desk.close(first)
  desk.session:drop(second)
  desk.session:update(31)
  desk.session:quit()
  desk.session:close()
  local reloaded = start(desk.native)
  local observed = reloaded.session:observe(panels.capability)
  local again = assert(observed.service):fromWindow(assert(observed.context), second.source, {
    pose = lovr.math.newMat4():translate(5, 0, -2),
  })
  expect.equal(again.source:getProperty 'lunette.slot', 2, 'the window keeps the second slot')
  expect.truthy(again.source:getProperty(vocabulary.WORKSPACE_PROPERTY) == nil, 'and nothing else is invented')
  reloaded.session:close()
end)

return test
