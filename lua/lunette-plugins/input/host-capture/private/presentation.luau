-- How the capture action and the capture notifications present host input capture. Each function maps the
-- native capture API's status or change to what the plugin shows, and reads nothing else.
-- docs/development/native/host-desktop.md#input-capture owns the states, sources, and reasons it names.

local lunette = require '@lunette'
local notifications = require '@lunette-contracts/notifications'

local presentation = {}

-- The menu action's id, which the wrist menu's default shortcuts name so that the gauntlet shows the capture state.
presentation.ACTION_ID = 'desktop/capture/toggle'
presentation.LABEL = 'Capture mouse and keyboard'

export type ActionState = {
  read selected: boolean,
  read icon: string,
}

-- A mouse, and the frame that capture closes around it, drawn white so that a renderer's tint gives them its ink.
local MOUSE = [[<rect x="8.5" y="5" width="7" height="14" rx="3.5"/><path d="M12 8v3"/>]]
local FRAME =
  [[<path d="M3 8V5a2 2 0 0 1 2-2h3M16 3h3a2 2 0 0 1 2 2v3M21 16v3a2 2 0 0 1-2 2h-3M8 21H5a2 2 0 0 1-2-2v-3"/>]]
local SVG =
  [[<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">]]

-- The mouse alone while capture is off, inside a faint frame while a start waits, and inside the frame while capture is
-- active.
presentation.ICONS = table.freeze {
  inactive = `{SVG}{MOUSE}</svg>`,
  pending = `{SVG}{MOUSE}<g opacity="0.5">{FRAME}</g></svg>`,
  active = `{SVG}{MOUSE}{FRAME}</svg>`,
} :: { [string]: string }

-- The capture sources and the reasons a change gives, as the native capture API names them.
type Source = index<lunette.InputCaptureUnavailable, 'source'>
type Reason = index<lunette.InputCaptureChangedEvent, 'reason'>

local SOURCE_NAMES: { [Source]: string } = {
  evdev = 'Input devices',
  portal = 'Desktop portal',
  windows = 'Windows input hooks',
}

-- Why each source cannot capture, one sentence per source.
local function unavailable(list: { lunette.InputCaptureUnavailable }): string
  if #list == 0 then
    return 'No capture source opened on this host.'
  end
  local sentences: { string } = {}
  for _, entry in list do
    local reason = string.gsub(entry.reason, '%.$', '')
    table.insert(sentences, `{SOURCE_NAMES[entry.source] or entry.source}: {reason}.`)
  end
  return table.concat(sentences, ' ')
end

function presentation.action(status: lunette.InputCaptureStatus): ActionState
  return { selected = status.state ~= 'inactive', icon = presentation.ICONS[status.state] }
end

-- What each automatic release says happened.
local RELEASES: { [Reason]: string } = {
  stall = 'lunette stopped responding.',
  hidden = 'The headset runtime stopped showing lunette.',
  locked = 'The host locked its screen.',
  inactive = 'The host switched to another virtual terminal or user session.',
  sleep = 'The host went to sleep.',
  deactivated = 'The host desktop deactivated portal capture.',
  ['hook-removed'] = "Windows removed lunette's input hook.",
  ['secure-desktop'] = 'Windows switched to the secure desktop.',
}

local RELEASED = 'The mouse and keyboard control the host desktop again.'
local KEPT = 'The mouse and keyboard still control the host desktop.'

-- An end of active capture, or of a start that never took the devices.
local function ended(event: lunette.InputCaptureChangedEvent, started: boolean): notifications.Notification
  local reason = event.reason
  local title = if started then 'Capture ended' else 'Capture did not start'
  local outcome = if started then RELEASED else KEPT
  if reason == nil or reason == 'chord' or reason == 'request' then
    return { title = if started then title else 'Capture start cancelled', body = outcome, level = 'info' }
  elseif reason == 'held' then
    local held = if event.detail then `{event.detail}.` else 'A key or button stayed held.'
    return { title = title, body = `{held} Release it and start capture again.`, level = 'warning' }
  elseif reason == 'failed' then
    local detail = if event.detail then `: {event.detail}` else ''
    return { title = title, body = `The capture source failed{detail}. {outcome}`, level = 'error' }
  end
  local release = RELEASES[reason] or `Capture ended with the reason {reason}.`
  return { title = title, body = `{release} {outcome}`, level = 'warning' }
end

local REFUSALS: { [Reason]: string } = {
  hidden = 'The headset runtime is not showing lunette.',
  locked = 'The host screen is locked. Unlock it, and start capture again.',
  inactive = 'Another virtual terminal or user session is in front on the host.',
}

local function refused(
  event: lunette.InputCaptureChangedEvent,
  status: lunette.InputCaptureStatus
): notifications.Notification
  local reason = event.reason
  if reason == nil or reason == 'unavailable' then
    return { title = 'Capture is unavailable', body = unavailable(status.unavailable), level = 'warning' }
  end
  return {
    title = 'Capture did not start',
    body = REFUSALS[reason] or `The start was refused with the reason {reason}.`,
    level = 'warning',
  }
end

-- What the notification for a change draws on beside the event: the status after the change, whether capture was active
-- before it, and the capture chord's input, when a bindings service names it.
export type Context = {
  read status: lunette.InputCaptureStatus,
  read active: boolean,
  read chord: string?,
}

-- The notification for a start, an end, or a refusal, or nil for a change that posts none.
function presentation.notice(event: lunette.InputCaptureChangedEvent, context: Context): notifications.Notification?
  if event.change == 'started' then
    local release = if context.chord
      then `Press {context.chord}, or use the wrist menu, to end it.`
      else 'Use the wrist menu to end it.'
    return {
      title = 'Capture started',
      body = `The mouse and keyboard control lunette, and the host desktop receives none of their input. {release}`,
      level = 'info',
    }
  elseif event.change == 'ended' then
    return ended(event, context.active)
  elseif event.change == 'refused' then
    return refused(event, context.status)
  end
  return nil
end

-- What a start waits for, by the reason that a pending change gives.
presentation.WAITING = table.freeze {
  opening = table.freeze {
    title = 'Capture is opening its input source',
    body = 'The host desktop may be asking for permission.',
    level = 'info',
  },
  held = table.freeze {
    title = 'Capture is waiting',
    body = 'Capture starts once no key or button is held.',
    level = 'info',
  },
  barrier = table.freeze {
    title = 'Capture starts at the screen edge',
    body = 'Move the host pointer past the right edge of the rightmost screen to start capture.',
    level = 'info',
  },
} :: { [string]: notifications.Notification }

return presentation
