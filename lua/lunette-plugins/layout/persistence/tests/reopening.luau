-- Covers an application that opens many windows again through adoption: each recognised window gets back its place, its
-- size in metres, and its content size, and the others share out the places that are left.
local testing = require '@testing'
local panels = require '@lunette-contracts/panels'
local vocabulary = require '@lunette-contracts/vocabulary'
local format = require '../private/format'
local expect = testing.expect
local test = testing.suite()

local ENTRIES = {
  'theme',
  'frame',
  'panels',
  'tags',
  'rules',
  'drops',
  'placement',
  'adoption',
  'desktop/adoption',
  'desktop/persistence',
}
local BLANK = 'Mozilla Firefox'
-- The size that the application gives a window by itself.
local WIDTH, HEIGHT = 1280, 1040

type Desk = { session: testing.Session, native: testing.Native, panels: panels.Service, process: testing.Process }
type Look = { x: number, width: number, height: number, across: number, down: number }

local function titled(page: string): string
  return page .. ' — Mozilla Firefox'
end

local function start(saved: string?): Desk
  local native = testing.native()
  native.events.saved = saved
  local session = testing.boot(ENTRIES, { native = native })
  return {
    session = session,
    native = native,
    panels = assert(session:observe(panels.capability).service),
    process = native.newProcess(100),
  }
end

local function open(desk: Desk, id: number, title: string, size: Look?): testing.Window
  local window = desk.native.newWindow(id, 'firefox', desk.process)
  window.title = title
  window.width, window.height = if size then size.across else WIDTH, if size then size.down else HEIGHT
  table.insert(desk.native.events.windows, window)
  desk.native.emit('onWindowOpened', { window = window })
  return window
end

local function panelOf(desk: Desk, window: testing.Window): panels.Panel
  return assert(desk.panels:forSource(window :: any), 'the window has a panel')
end

-- The client answers the last size asked of it, after which the panel follows.
local function answer(desk: Desk): ()
  for _, window in desk.native.events.windows do
    local request = window.requests[#window.requests]
    if window.configuring and request then
      window:answer(request.width, request.height)
    end
  end
  desk.panels:update()
  desk.session:update()
end

local function look(desk: Desk, window: testing.Window): Look
  local panel = panelOf(desk, window)
  return {
    x = (panel.pose:getPosition()),
    width = panel.width,
    height = panel.height,
    across = window.width,
    down = window.height,
  }
end

local function same(actual: Look, wanted: Look, label: string): ()
  for field, value in wanted :: any do
    expect.near((actual :: any)[field], value, 1e-3, `{label}: {field}`)
  end
end

-- Windows with their own places and sizes. The odd ones have a content size at a density, and the others only a width.
local function furnish(desk: Desk, count: number): { [string]: Look }
  local windows: { testing.Window } = {}
  for index = 1, count do
    windows[index] = open(desk, index, titled('Page ' .. index))
  end
  desk.session:update()
  for index, window in windows do
    local panel = panelOf(desk, window)
    panel:setPose(lovr.math.newMat4():translate(index, 1, -2))
    if index % 2 == 1 then
      assert(panel.setContentSize)(panel, 700 + index * 90, 600 + index * 70, 1 + index * 0.15)
    else
      panel:setSize(1 + index * 0.2, nil)
    end
    desk.session:drop(panel)
  end
  answer(desk)
  local looks: { [string]: Look } = {}
  for index, window in windows do
    looks['Page ' .. index] = look(desk, window)
  end
  return looks
end

local function leave(desk: Desk): string
  desk.session:quit()
  desk.session:close()
  return assert(desk.native.events.saved)
end

-- A fixed permutation, so that a failure repeats.
local function shuffled(count: number, stride: number): { number }
  local order: { number } = {}
  for index = 0, count - 1 do
    order[index + 1] = (index * stride) % count + 1
  end
  return order
end

test('every window gets its place, size, and content size back, whatever the order', function(): ()
  local before = start()
  local looks = furnish(before, 7)
  local saved = leave(before)
  for restart = 1, 3 do
    local desk = start(saved)
    local windows: { [number]: testing.Window } = {}
    for position, page in shuffled(7, restart + 1) do
      windows[page] = open(desk, position, BLANK)
      desk.session:update()
    end
    for _, page in shuffled(7, 6 - restart) do
      windows[page].title = titled('Page ' .. page)
      desk.session:update()
      -- Some clients answer at once, and others after the next window is recognised.
      if page % 2 == 0 then
        answer(desk)
      end
    end
    answer(desk)
    for page, window in windows do
      same(look(desk, window), looks['Page ' .. page], `restart {restart}, page {page}`)
    end
    saved = leave(desk)
  end
end)

test('a save before the clients answer keeps the sizes that were asked of them', function(): ()
  local before = start()
  local looks = furnish(before, 3)
  local saved = leave(before)
  local desk = start(saved)
  for index, page in { 3, 1, 2 } do
    open(desk, index, titled('Page ' .. page))
  end
  desk.session:update()
  saved = leave(desk)
  local again = start(saved)
  local windows: { testing.Window } = {}
  for page = 1, 3 do
    windows[page] = open(again, page, titled('Page ' .. page))
  end
  again.session:update()
  answer(again)
  for page, window in windows do
    same(look(again, window), looks['Page ' .. page], `page {page}`)
  end
  again.session:close()
end)

test(
  'a save while a client is late in a drag keeps the size that was asked with the place that belongs to it',
  function(): ()
    local before = start()
    furnish(before, 1)
    local window = before.native.events.windows[1]
    local panel = panelOf(before, window)
    local width, height, across, down = panel.width, panel.height, window.width, window.height
    local corner = vector.pack(panel.pose:mul(-width / 2, height / 2, 0))
    local anchor = {
      pose = lovr.math.newMat4(panel.pose),
      width = width,
      height = height,
      curve = 0,
      axis = 0,
      edges = { horizontal = 'right', vertical = 'bottom' },
    } :: vocabulary.Anchor
    assert(panel.setContentSize)(panel, across + 300, down + 200, nil, anchor)
    -- The client has drawn a size on the way, and has yet to answer when lunette ends.
    window.width, window.height = across + 100, down + 50
    before.panels:update()
    expect.truthy(panel.resizing, 'the client is late')
    local desk = start(leave(before))
    local again = open(desk, 1, titled 'Page 1')
    desk.session:update()
    answer(desk)
    expect.equal(again.width, across + 300, 'the client is asked for the size of the drag')
    expect.equal(again.height, down + 200, 'in both dimensions')
    local restored = panelOf(desk, again)
    expect.near(restored.width, width * (across + 300) / across, 1e-9, 'at the density of the panel')
    local kept = vector.pack(restored.pose:mul(-restored.width / 2, restored.height / 2, 0))
    expect.near(vector.magnitude(kept - corner), 0, 1e-6, 'and its still corner is where the drag left it')
    desk.session:close()
  end
)

test('windows that are never recognised share out the places that are left', function(): ()
  local before = start()
  local looks = furnish(before, 6)
  local saved = leave(before)
  local desk = start(saved)
  local windows: { [number]: testing.Window } = {}
  for position, page in { 4, 6, 2, 1, 3, 5 } do
    windows[page] = open(desk, position, BLANK)
  end
  desk.session:update()
  for _, page in { 5, 1, 4, 6 } do
    windows[page].title = titled('Page ' .. page)
    desk.session:update()
  end
  answer(desk)
  for _, page in { 5, 1, 4, 6 } do
    same(look(desk, windows[page]), looks['Page ' .. page], `page {page}`)
  end
  local function leftover(label: string): ()
    local first, second = look(desk, windows[2]), look(desk, windows[3])
    expect.near(math.min(first.x, second.x), 2, 1e-4, label .. ': one stands at one place')
    expect.near(math.max(first.x, second.x), 3, 1e-4, label .. ': and one at the other')
    expect.equal(first.across, WIDTH, label .. ': their clients keep their own content size')
    expect.equal(second.across, WIDTH, label .. ': both of them')
  end
  leftover 'while they are compared'
  desk.session:update(31)
  desk.session:update(31)
  leftover 'afterwards'
  local loaded = format.read(assert(desk.native.events.saved))
  local places: { [number]: boolean } = {}
  for _, entry in loaded.file.entries do
    places[math.round((assert(vocabulary.decodePose(entry.pose)):getPosition()))] = true
  end
  for index = 1, 6 do
    expect.truthy(places[index], `the file still has place {index}`)
  end
  desk.session:close()
end)

test('the last window is recognised by elimination, but not one of two', function(): ()
  local before = start()
  local looks = furnish(before, 4)
  local saved = leave(before)
  local desk = start(saved)
  local windows: { testing.Window } = {}
  for page = 1, 4 do
    windows[page] = open(desk, page, if page <= 2 then titled('Page ' .. page) else BLANK)
  end
  desk.session:update()
  desk.session:update(5)
  answer(desk)
  expect.equal(windows[3].width, WIDTH, 'two unrecognised windows can be either')
  windows[4].title = titled 'Page 4'
  desk.session:update()
  desk.session:update(4)
  answer(desk)
  same(look(desk, windows[3]), looks['Page 3'], 'the last window')
  desk.session:close()
end)

test('windows whose titles changed are told apart by the sizes that they open at', function(): ()
  local before = start()
  local looks = furnish(before, 5)
  local saved = leave(before)
  local desk = start(saved)
  local windows: { [number]: testing.Window } = {}
  for position, page in { 5, 3, 1, 4, 2 } do
    local title = titled(if page <= 2 then 'Page ' .. page else 'Changed ' .. page)
    windows[page] = open(desk, position, title, looks['Page ' .. page])
  end
  desk.session:update()
  desk.session:update(4)
  answer(desk)
  for page, window in windows do
    same(look(desk, window), looks['Page ' .. page], `page {page}`)
  end
  desk.session:close()
end)

test('a window that was saved on a blank page returns by the size that it opens at', function(): ()
  local before = start()
  local looks = furnish(before, 5)
  for _, window in before.native.events.windows do
    if window.title == titled 'Page 3' or window.title == titled 'Page 5' then
      window.title = BLANK
    end
  end
  before.session:update(31)
  local saved = leave(before)
  local desk = start(saved)
  local windows: { [number]: testing.Window } = {}
  for position, page in { 5, 3, 1, 4, 2 } do
    local blank = page == 3 or page == 5
    windows[page] = open(desk, position, if blank then BLANK else titled('Page ' .. page), looks['Page ' .. page])
  end
  desk.session:update()
  desk.session:update(4)
  answer(desk)
  for page, window in windows do
    same(look(desk, window), looks['Page ' .. page], `page {page}`)
  end
  desk.session:close()
end)

test('windows on the same page each take one of its places', function(): ()
  local before = start()
  local first, second = open(before, 1, titled 'Same'), open(before, 2, titled 'Same')
  before.session:update()
  panelOf(before, first):setPose(lovr.math.newMat4():translate(4, 1, -2))
  panelOf(before, second):setPose(lovr.math.newMat4():translate(5, 1, -2))
  local desk = start(leave(before))
  local one, other = open(desk, 1, titled 'Same'), open(desk, 2, titled 'Same')
  desk.session:update()
  local at, elsewhere = look(desk, one).x, look(desk, other).x
  expect.near(math.min(at, elsewhere), 4, 1e-4, 'one place')
  expect.near(math.max(at, elsewhere), 5, 1e-4, 'and the other')
  desk.session:close()
end)

test('an entry without a content size takes a window off the density of the slot it opened in', function(): ()
  local function entry(slot: number, at: number, title: string?, size: string): string
    local pose = vocabulary.encodePose(lovr.math.newMat4():translate(at, 1, -2))
    local named = if title then `title = '{title}',` else ''
    return `\{ kind = 'window', key = 'firefox', slot = {slot}, pose = '{pose}', {size} tags = \{}, {named} },`
  end
  local probe = start()
  open(probe, 1, titled 'Wanted')
  probe.session:update()
  local fingerprint = assert(string.match(leave(probe), 'title = "(%x+)"'))
  local desk = start(
    'return { version = 6, entries = {'
      .. entry(1, 1, nil, 'width = 2.264, height = 2.716, contentWidth = 1337, contentHeight = 1604, density = 590.5,')
      .. entry(2, 2, fingerprint, 'width = 2, height = 1.625,')
      .. '} }'
  )
  local window = open(desk, 1, BLANK)
  desk.session:update()
  window.title = titled 'Wanted'
  desk.session:update()
  answer(desk)
  local panel = panelOf(desk, window)
  expect.near((panel.pose:getPosition()), 2, 1e-4, 'the place')
  expect.equal(panel.density, nil, 'the other slot does not lend its density')
  expect.truthy(math.abs(panel.width - 2) < 1e-4 or math.abs(panel.height - 1.625) < 1e-4, 'it fits the saved size')
  desk.session:close()
end)

test(
  'a window that opens later stands in front of its application and leaves absent windows their slots',
  function(): ()
    local before = start()
    furnish(before, 3)
    local desk = start(leave(before))
    local first = open(desk, 1, BLANK)
    desk.session:update()
    desk.session:update(31)
    desk.session:update()
    expect.near(look(desk, first).x, 1, 1e-4, 'the first window takes the first place')
    local later = open(desk, 2, BLANK)
    desk.session:update()
    expect.near(look(desk, later).x, 1, 1e-4, 'a later one opens in front of it')
    expect.truthy(select(3, panelOf(desk, later).pose:getPosition()) > -2, 'and nearer')
    local wanted = open(desk, 3, titled 'Page 2')
    desk.session:update()
    expect.near(look(desk, wanted).x, 2, 1e-4, 'a window that the user brings back still finds its place')
    desk.session:close()
  end
)

test('a source reload keeps places and still compares new windows', function(): ()
  local before = start()
  furnish(before, 3)
  local desk = start(leave(before))
  local known, unknown = open(desk, 1, titled 'Page 3'), open(desk, 2, BLANK)
  desk.session:update()
  local saved = leave(desk)
  local reloaded = testing.native()
  reloaded.events.saved = saved
  table.insert(reloaded.events.windows, known)
  table.insert(reloaded.events.windows, unknown)
  local session = testing.boot(ENTRIES, { native = reloaded })
  local again: Desk = {
    session = session,
    native = reloaded,
    panels = assert(session:observe(panels.capability).service),
    process = known.process :: any,
  }
  session:update()
  expect.near(look(again, known).x, 3, 1e-4, 'the recognised window stays')
  unknown.title = titled 'Page 2'
  session:update()
  expect.near(look(again, unknown).x, 2, 1e-4, 'the other is recognised after the reload')
  session:close()
end)

return test
