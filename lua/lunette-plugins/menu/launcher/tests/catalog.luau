local testing = require '@testing'
local contract = require '@lunette-contracts/applications'
local catalog = require '../private/catalog'
local launches = require '../private/launches'
local expect = testing.expect
local test = testing.suite()

local function application(id: string, categories: { string }, terminal: boolean?): contract.Application
  return { id = id, name = id, argv = { id, '--new' }, categories = categories, terminal = terminal == true }
end

test('an application sits under its first main category, and under none without one', function()
  expect.equal(catalog.category { 'GTK', 'AudioVideo', 'Utility' }, 'Media')
  expect.equal(catalog.category { 'Network', 'WebBrowser' }, 'Internet')
  expect.equal(catalog.category { 'Game' }, 'Games')
  expect.equal(catalog.category { 'X-Custom' }, nil)
  expect.equal(catalog.category {}, nil)
end)

test('a terminal application runs inside the configured or the first listed terminal', function()
  local top = application('htop', { 'System' }, true)
  local applications = { application('editor', { 'Utility' }), application('foot', { 'TerminalEmulator' }), top }
  local function command(terminal: { string }?): string
    local built = catalog.command(top, applications, terminal)
    return if built then table.concat(built, ' ') else 'none'
  end
  expect.equal(command(), 'foot --new -e htop --new')
  expect.equal(command { 'kitty', '--' }, 'kitty -- htop --new')
  expect.equal(catalog.command(top, { top }, nil), nil, 'there is no terminal')
  expect.equal(table.concat(assert(catalog.command(applications[1], applications, nil)), ' '), 'editor --new')
end)

test('the terminal to open by itself is the configured one without its command flag, or the first listed', function()
  local shell = application('zsh-here', { 'TerminalEmulator' }, true)
  local listed = { application('editor', {}), shell, application('foot', { 'System', 'TerminalEmulator' }) }
  local function opened(terminal: { string }?): string
    local found = catalog.terminal(listed, terminal)
    return if found then `{found.id}: {table.concat(found.argv, ' ')}` else 'none'
  end
  expect.equal(opened(), 'foot: foot --new', 'one that needs a terminal itself does not count')
  expect.equal(opened { '/usr/bin/foot', '-e' }, 'foot: /usr/bin/foot', 'the listed application names the window')
  expect.equal(opened { 'wezterm', 'start', '--' }, 'wezterm: wezterm start', 'an unlisted one')
  expect.equal(opened { 'kitty' }, 'kitty: kitty')
  expect.equal(catalog.terminal({}, nil), nil, 'there is none')
end)

local function started(name: string, x: number): launches.Started
  return { name = name, ids = { string.lower(name) }, pose = lovr.math.newMat4():translate(x, 0, 0) }
end

test('only the first window of a launch takes its place, and a launch expires', function()
  local pending: launches.Launches = {}
  local editor = started('Editor', 1)
  launches.add(pending, 7, editor)
  expect.equal(launches.claim(pending, 7, nil, 1), editor.pose)
  expect.equal(launches.claim(pending, 7, nil, 1), editor.pose, 'the same window resolves again')
  expect.equal(launches.claim(pending, 7, 'editor', 2), nil, 'a later window')
  launches.add(pending, 8, started('Other', 1))
  launches.age(pending, launches.EXPIRY)
  expect.equal(launches.claim(pending, 8, nil, 3), nil, 'no window in time')
end)

test('a window that another process connects for is matched by its application id', function()
  local pending: launches.Launches = {}
  local first, second = started('VLC', 1), started('VLC', 2)
  launches.add(pending, 7, first)
  launches.age(pending, 1)
  launches.add(pending, 8, second)
  expect.equal(launches.claim(pending, 99, 'firefox', 1), nil, 'another application')
  expect.equal(launches.claim(pending, nil, 'vlc', 2), second.pose, 'the newest launch')
  expect.equal(launches.claim(pending, nil, 'vlc', 3), first.pose, 'then the one before it')
  expect.equal(launches.claim(pending, nil, 'vlc', 2), second.pose, 'each window keeps its launch')
  expect.equal(launches.claim(pending, nil, 'vlc', 4), nil, 'and a further one has none')
end)

return test
