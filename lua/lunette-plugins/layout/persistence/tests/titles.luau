-- Covers which window titles tell a window apart from its application's other windows.
local testing = require '@testing'
local titles = require '../private/titles'
local expect = testing.expect
local test = testing.suite()

test('a title that names the application beside a page or a document identifies the window', function(): ()
  for _, case in
    {
      { 'Release notes — Mozilla Firefox', 'firefox' },
      { 'Inbox - Google Chrome', 'google-chrome' },
      { 'plan - vault - Obsidian v1.9.14', 'md.obsidian.Obsidian' },
      { 'main.rs - project - Visual Studio Code', 'code' },
      { 'report.odt — LibreOffice Writer', 'libreoffice-writer' },
      { 'Player - film.mkv', 'org.example.Player' },
    }
  do
    expect.truthy(titles.fingerprint(case[1], case[2]), case[1])
  end
end)

test('a title that another window can have as well does not', function(): ()
  for _, case in
    {
      { 'Mozilla Firefox', 'firefox' },
      { 'Obsidian', 'md.obsidian.Obsidian' },
      { '~/projects/example', 'com.example.terminal' },
      { 'vim - notes.txt', 'com.example.terminal' },
      { 'task - complete', 'com.example.terminal' },
      { ' — Mozilla Firefox', 'firefox' },
      { '(3) — Mozilla Firefox', 'firefox' },
      { '', 'firefox' },
    }
  do
    expect.equal(titles.fingerprint(case[1], case[2]), nil, case[1])
  end
  expect.equal(titles.fingerprint(nil, 'firefox'), nil, 'a window without a title')
end)

test('counts, marks, and versions do not change a fingerprint, and other text does', function(): ()
  local function firefox(title: string): string
    return assert(titles.fingerprint(title .. ' — Mozilla Firefox', 'firefox'))
  end
  expect.equal(firefox '(12) Chat', firefox 'Chat', 'an unread count')
  expect.equal(firefox '● Chat', firefox 'Chat', 'a mark')
  expect.equal(firefox 'Inbox (5) - Mail', firefox 'Inbox (12) - Mail', 'a count at the end of a part')
  expect.equal(firefox 'Inbox (5)', firefox 'Inbox', 'a count at the end')
  expect.falsy(firefox 'report (1).pdf' == firefox 'report (2).pdf', 'a number inside a name')
  expect.falsy(firefox 'Chat' == firefox 'Chats', 'another page')
  expect.falsy(
    firefox 'Chat' == titles.fingerprint('Chat — Mozilla Firefox Private Browsing', 'firefox'),
    'a private window'
  )
  expect.equal(
    titles.fingerprint('plan - Obsidian v1.9.14', 'md.obsidian.Obsidian'),
    titles.fingerprint('plan - Obsidian v1.10.0', 'md.obsidian.Obsidian'),
    'an update'
  )
end)

test('a fingerprint does not contain the title', function(): ()
  local fingerprint = assert(titles.fingerprint('Secret plans — Mozilla Firefox', 'firefox'))
  expect.truthy(string.match(fingerprint, '^%x+$') and #fingerprint == 16, fingerprint)
end)

return test
