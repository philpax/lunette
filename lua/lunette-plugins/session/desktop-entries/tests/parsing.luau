-- How one desktop entry, its command, and the user's locale are read.
local testing = require '@testing'
local entry = require '../private/entry'
local exec = require '../private/exec'
local expect = testing.expect
local test = testing.suite()

local PLAIN: entry.Preferences = { locales = {}, desktops = { 'niri' } }

local function parse(lines: { string }, preferences: entry.Preferences?): any
  return entry.parse('app', table.concat(lines, '\n'), preferences or PLAIN)
end

test('a command is split by the quoting rules, and its field codes go', function()
  local function split(value: string): string
    local argv = exec.split(value, 'An App')
    return if argv then table.concat(argv, '|') else 'nil'
  end
  expect.equal(split 'app %U --new', 'app|--new')
  expect.equal(split '"/opt/my app/run" "a \\"b\\" \\$c" 100%%', '/opt/my app/run|a "b" $c|100%')
  expect.equal(split "sh -c 'exec app; true'", 'sh|-c|exec app; true')
  expect.equal(split 'app --title=%c ""', 'app|--title=An App|')
  expect.equal(split 'app "open', 'nil', 'an open quote')
  expect.equal(split 'app %z', 'nil', 'an unknown code')
  expect.equal(split '%f', 'nil', 'no program')
end)

test('the name follows the locale, and other groups are left alone', function()
  local lines = {
    '[Desktop Entry]',
    'Type=Application',
    'Name=Files',
    'Name[de]=Dateien',
    'Name[de_AT]=Dateien AT',
    'Exec=files',
    'Categories=System;Utility;',
    'Terminal=true',
    'Path=/srv',
    '[Desktop Action new]',
    'Name=New window',
    'Exec=files --new',
  }
  local plain = parse(lines)
  expect.equal(plain.name, 'Files')
  expect.equal(table.concat(plain.categories, ' '), 'System Utility')
  expect.truthy(plain.terminal and plain.directory == '/srv')
  expect.equal(parse(lines, { locales = entry.locales 'de_CH.UTF-8', desktops = {} }).name, 'Dateien')
  expect.equal(parse(lines, { locales = entry.locales 'de_AT', desktops = {} }).name, 'Dateien AT')
  expect.equal(table.concat(entry.locales 'sr_RS.UTF-8@latin', ' '), 'sr_RS@latin sr_RS sr@latin sr')
  expect.equal(#entry.locales 'C.UTF-8', 0)
end)

test('an entry that is not for this desktop, hides itself, or lacks a key is left out', function()
  local function with(...: string): any
    return parse { '[Desktop Entry]', 'Type=Application', 'Name=App', 'Exec=app', ... }
  end
  expect.truthy(with())
  expect.truthy(with 'OnlyShowIn=GNOME;niri;')
  expect.equal(with 'OnlyShowIn=GNOME;', nil)
  expect.equal(with 'NotShowIn=niri;', nil)
  expect.equal(with 'NoDisplay=true', nil)
  expect.equal(parse { '[Desktop Entry]', 'Type=Link', 'Name=App', 'Exec=app' }, nil)
  expect.equal(parse { '[Desktop Entry]', 'Type=Application', 'Exec=app' }, nil)
end)

return test
