-- Covers which windows count as ignoring a close request, what they may be waiting for, and what the user reads.
local testing = require '@testing'
local closing = require '../private/closing'
local expect = testing.expect
local test = testing.suite()

-- The messages after some seconds, one second at a time.
local function after(waiting: closing.Waiting, all: { any }, seconds: number): string
  local read: { string } = {}
  for _ = 1, seconds do
    for _, ignored in closing.ignored(waiting, all, 1) do
      local title, body = closing.message(ignored)
      table.insert(read, title .. ': ' .. body)
    end
  end
  return table.concat(read, ' | ')
end

test('a window that stays is reported once, with the newer window of its application that was open already', function()
  local native = testing.native()
  local bridge = native.newProcess(1)
  local player, dialog, other =
    native.newWindow(1, 'vlc', bridge), native.newWindow(2, 'vlc', bridge), native.newWindow(3, 'steam', bridge)
  player.title, dialog.title, other.title = 'VLC', 'Open a file', 'Steam'
  local all = { player, dialog, other }
  local waiting: closing.Waiting = {}
  closing.asked(waiting, player, all)
  expect.equal(after(waiting, all, 2), '', 'an application has some time to close it')
  closing.asked(waiting, player, all)
  expect.equal(
    after(waiting, all, 1),
    'VLC is still open: It may be waiting for its window "Open a file".',
    'a repeated request does not start the time again'
  )
  expect.equal(after(waiting, all, 10), '', 'and it is reported once')
  -- A second instance of the application has the same id and its own process.
  local instance = native.newWindow(4, 'vlc', native.newProcess(2))
  closing.asked(waiting, dialog, { player, dialog, other, instance })
  expect.equal(
    after(waiting, { player, dialog, other, instance }, 3),
    'Open a file is still open: It was asked to close. It may be waiting for an answer, or not responding.',
    'neither an older window nor another instance blocks it'
  )
end)

test('a window that closes, or whose application answers with a new window, is not reported', function()
  local native = testing.native()
  local process = native.newProcess(1)
  local editor = native.newWindow(1, 'editor', process)
  local all = { editor }
  local waiting: closing.Waiting = {}
  closing.asked(waiting, editor, all)
  table.insert(all, native.newWindow(2, 'editor', process))
  expect.equal(after(waiting, all, 10), '', 'a question about unsaved changes is the answer')
  closing.asked(waiting, editor, all)
  table.insert(all, native.newWindow(3, 'player', native.newProcess(2)))
  expect.truthy(after(waiting, all, 3) ~= '', "another application's window is not")
  closing.asked(waiting, editor, all)
  editor.dead = true
  expect.equal(after(waiting, all, 10), '', 'nor is one that closed')
  expect.equal(next(waiting), nil, 'and nothing is left to watch')
end)

return test
