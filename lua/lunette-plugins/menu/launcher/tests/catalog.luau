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

test('only the first window of a launch takes its place, and a launch expires', function()
  local pending: launches.Launches = {}
  local pose = lovr.math.newMat4():translate(1, 0, 0)
  launches.add(pending, 7, 'Editor', pose)
  expect.equal(launches.claim(pending, 7, 1), pose)
  expect.equal(launches.claim(pending, 7, 1), pose, 'the same window resolves again')
  expect.equal(launches.claim(pending, 7, 2), nil, 'a later window')
  launches.add(pending, 8, 'Other', pose)
  launches.age(pending, launches.EXPIRY)
  expect.equal(launches.claim(pending, 8, 3), nil, 'no window in time')
end)

return test
