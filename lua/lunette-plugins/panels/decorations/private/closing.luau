-- Watches the windows that were asked to close, because an application can ignore the request without a sign: a Qt
-- application drops it while one of its dialogs blocks the window. A window that opens after the request is the
-- application's answer, such as a question about unsaved changes, so it ends the watch.
local lunette = require '@lunette'

local closing = {}

-- Seconds that an application has to close a window before the user hears that it stays.
closing.PATIENCE = 3

-- A request, and the newest window of the desktop when it was made, by the window's id.
type Asked = { read window: lunette.Window, read newest: number, left: number }
export type Waiting = { [number]: Asked }

-- A window that stays, and the newer window of its application that may block it.
export type Ignored = { read window: lunette.Window, read blocker: lunette.Window? }

-- Whether two windows belong to one running application. Every X11 window has the X11 bridge's process, so the process
-- alone does not tell.
local function related(first: lunette.Window, second: lunette.Window): boolean
  local one, other = first.process, second.process
  return first.appId ~= nil and first.appId == second.appId and one ~= nil and other ~= nil and one.id == other.id
end

-- Notes a request. A repeated one changes nothing while the first waits.
function closing.asked(waiting: Waiting, window: lunette.Window, all: { read [number]: lunette.Window }): ()
  if window.dead or waiting[window.id] then
    return
  end
  local newest = window.id
  for _, other in all do
    newest = math.max(newest, other.id)
  end
  waiting[window.id] = { window = window, newest = newest, left = closing.PATIENCE }
end

-- The windows whose applications have ignored a request for long enough, each once.
function closing.ignored(waiting: Waiting, all: { read [number]: lunette.Window }, dt: number): { Ignored }
  local ignored: { Ignored } = {}
  for id, asked in waiting do
    local answered = asked.window.dead
    local blocker: lunette.Window? = nil
    for _, other in all do
      if other.dead or other.id <= id or not related(asked.window, other) then
        continue
      elseif other.id > asked.newest then
        answered = true
      elseif blocker == nil or other.id > blocker.id then
        blocker = other
      end
    end
    asked.left -= dt
    if answered then
      waiting[id] = nil
    elseif asked.left <= 0 then
      waiting[id] = nil
      table.insert(ignored, { window = asked.window, blocker = blocker })
    end
  end
  return ignored
end

local function nameOf(window: lunette.Window): string
  return window.title or window.appId or 'The window'
end

-- What the user reads about a window that stays.
function closing.message(ignored: Ignored): (string, string)
  local blocker = ignored.blocker
  return `{nameOf(ignored.window)} is still open`,
    if blocker
      then `It may be waiting for its window "{nameOf(blocker)}".`
      else 'It was asked to close. It may be waiting for an answer, or not responding.'
end

return closing
