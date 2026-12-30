-- The applications that the provider lists from a host's desktop entries, from the shell's output to the list.
local testing = require '@testing'
local adapter = require '@lunette-plugin/adapter'
local applications = require '@lunette-contracts/applications'
local desktop = require '@lunette-desktop'
local expect = testing.expect
local test = testing.suite()

local function file(...: string): string
  return '[Desktop Entry]\nType=Application\n' .. table.concat({ ... }, '\n') .. '\n'
end

type Variables = { [string]: string }

local function start(
  files: { [string]: string },
  variables: Variables
): (testing.Session, applications.Service, adapter.Context)
  local entries = {}
  for _, entry in desktop.compose() do
    if entry.id == 'frame' or entry.id == 'applications' then
      table.insert(entries, entry)
    end
  end
  local owner: adapter.Context? = nil
  table.insert(entries, {
    id = 'testing/observer',
    definition = adapter.define {
      name = 'testing/observer',
      requires = { applications.capability },
      init = function(context: adapter.Context): ()
        owner = context
      end,
    },
  })
  local session = testing.boot(entries)
  local native = session.native
  native.events.hostFiles = files
  local lines: { string } = {}
  for _, name in { 'HOME', 'XDG_DATA_HOME', 'XDG_DATA_DIRS', 'LC_ALL', 'LC_MESSAGES', 'LANG', 'XDG_CURRENT_DESKTOP' } do
    table.insert(lines, variables[name] or '')
  end
  local output = table.concat(lines, '\n') .. '\n'
  -- A pipe can part the output anywhere.
  for _, text in { string.sub(output, 1, 9), string.sub(output, 10) } do
    native.emit('onProcessOutput', { process = native.events.spawned[1], stream = 'stdout', text = text })
  end
  return session, assert(session:observe(applications.capability).service), assert(owner)
end

local function settle(): ()
  for _ = 1, 60 do
    lovr.update(0.016)
  end
end

local function listed(service: applications.Service): string
  local result: { string } = {}
  for _, application in service:list() do
    table.insert(result, `{application.id}:{application.name}:{table.concat(application.argv :: { string }, '|')}`)
  end
  return table.concat(result, ', ')
end

test('the entries of every data directory are listed by name, and the first directory decides', function()
  local session, service = start({
    ['/home/u/.local/share/applications/foot.desktop'] = file('Name=My terminal', 'Exec=foot --mine'),
    ['/home/u/.local/share/applications/hidden.desktop'] = file('Name=Hidden', 'Exec=hidden', 'Hidden=true'),
    ['/usr/share/applications/foot.desktop'] = file('Name=Foot', 'Exec=foot'),
    ['/usr/share/applications/hidden.desktop'] = file('Name=Hidden', 'Exec=hidden'),
    ['/usr/share/applications/kde/editor.desktop'] = file('Name=an editor', 'Exec=editor %U'),
    ['/usr/share/applications/mimeinfo.cache'] = 'Name=no entry',
  }, { HOME = '/home/u', XDG_DATA_DIRS = '/nowhere:/usr/share/' })
  expect.equal(listed(service), '', 'nothing before the scan')
  settle()
  expect.equal(listed(service), 'kde-editor:an editor:editor, foot:My terminal:foot|--mine')
  session:close()
end)

test('a later look finds what was installed since and tells its listeners once', function()
  local session, service, owner = start({
    ['/data/applications/a.desktop'] = file('Name=A', 'Exec=a'),
  }, { HOME = '/home/u', XDG_DATA_DIRS = '/data' })
  settle()
  local changes = 0
  service:onChanged(owner :: any, {
    run = function(): ()
      changes += 1
    end,
  })
  session.native.events.hostFiles['/data/applications/b.desktop'] = file('Name=B', 'Exec=b')
  service:refresh()
  settle()
  expect.equal(listed(service), 'a:A:a', 'a fresh list is not read again')
  lovr.update(5)
  service:refresh()
  settle()
  expect.equal(listed(service), 'a:A:a, b:B:b')
  lovr.update(5)
  service:refresh()
  settle()
  expect.equal(changes, 1, 'an unchanged list is no news')
end)

return test
