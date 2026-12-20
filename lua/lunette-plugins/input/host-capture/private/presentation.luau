-- How the capture toggle action and the capture notifications present host input capture. Each function maps the
-- native capture API's status or change to what the plugin shows, and reads nothing else.
-- docs/development/native/host-desktop.md#input-capture owns the states, sources, and reasons it names.

local lunette = require '@lunette'
local notifications = require '@lunette-contracts/notifications'

local presentation = {}

-- The menu action's id, which the wrist menu's default shortcuts name so that the gauntlet shows the capture state.
presentation.ACTION_ID = 'desktop/capture/toggle'
presentation.LABEL = 'Capture mouse and keyboard'

-- The capture toggle's state as the menu action shows it. A reason disables the action, and false enables it.
export type ActionState = {
  read selected: boolean,
  read icon: string,
  read disabledReason: string | false,
}

-- A mouse, and the frame that capture closes around it, drawn white so that a renderer's tint gives them its ink.
local MOUSE = [[<rect x="8.5" y="5" width="7" height="14" rx="3.5"/><path d="M12 8v3"/>]]
local FRAME =
  [[<path d="M3 8V5a2 2 0 0 1 2-2h3M16 3h3a2 2 0 0 1 2 2v3M21 16v3a2 2 0 0 1-2 2h-3M8 21H5a2 2 0 0 1-2-2v-3"/>]]
local SVG =
  [[<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">]]

-- The mouse alone while capture is off, inside a faint frame while a start waits, inside the frame while capture is
-- active, and struck through while no source works.
presentation.ICONS = table.freeze {
  inactive = `{SVG}{MOUSE}</svg>`,
  pending = `{SVG}{MOUSE}<g opacity="0.5">{FRAME}</g></svg>`,
  active = `{SVG}{MOUSE}{FRAME}</svg>`,
  unavailable = `{SVG}<g opacity="0.5">{MOUSE}</g><path d="M3 3l18 18"/></svg>`,
}

-- The capture sources and the reasons a change gives, as the native capture API names them.
type Source = index<lunette.InputCaptureUnavailable, 'source'>
type Reason = index<lunette.InputCaptureChangedEvent, 'reason'>

local OPENING = 'Capture is still opening its input sources.'
local BARRIER = 'Capture starts when the host pointer crosses the right edge of the rightmost screen.'

local SOURCE_NAMES: { [Source]: string } = {
  evdev = 'Input devices',
  portal = 'Desktop portal',
  windows = 'Windows input hooks',
}

-- Whether the native layer has yet to open its sources: it reports no source and no reason until it does.
function presentation.opening(status: lunette.InputCaptureStatus): boolean
  return status.source == nil and #status.unavailable == 0
end

-- Why each source cannot capture, one sentence per source.
function presentation.unavailable(list: { lunette.InputCaptureUnavailable }): string
  local sentences: { string } = {}
  for _, entry in list do
    local reason = string.gsub(entry.reason, '%.$', '')
    table.insert(sentences, `{SOURCE_NAMES[entry.source] or entry.source}: {reason}.`)
  end
  return table.concat(sentences, ' ')
end

-- The action ends a pending or active capture, starts one where a request can, and otherwise explains why it cannot.
function presentation.action(status: lunette.InputCaptureStatus): ActionState
  if status.state == 'active' then
    return { selected = true, icon = presentation.ICONS.active, disabledReason = false }
  elseif status.state == 'pending' then
    return { selected = true, icon = presentation.ICONS.pending, disabledReason = false }
  elseif presentation.opening(status) then
    return { selected = false, icon = presentation.ICONS.inactive, disabledReason = OPENING }
  elseif not status.available then
    return {
      selected = false,
      icon = presentation.ICONS.unavailable,
      disabledReason = 'Capture is unavailable. ' .. presentation.unavailable(status.unavailable),
    }
  elseif status.activation == 'barrier' then
    return { selected = false, icon = presentation.ICONS.inactive, disabledReason = BARRIER }
  end
  return { selected = false, icon = presentation.ICONS.inactive, disabledReason = false }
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

local function ended(event: lunette.InputCaptureChangedEvent): notifications.Notification
  local reason = event.reason
  if reason == 'held' then
    -- The start waited and never took the devices, so nothing is released.
    local held = if event.detail then `{event.detail}.` else 'A key or button stayed held.'
    return { title = 'Capture did not start', body = `{held} Release it and start capture again.`, level = 'warning' }
  end
  if reason == nil or reason == 'toggle' or reason == 'request' then
    return { title = 'Capture ended', body = RELEASED, level = 'info' }
  elseif reason == 'failed' then
    local detail = if event.detail then `: {event.detail}` else ''
    return { title = 'Capture ended', body = `The capture source failed{detail}. {RELEASED}`, level = 'error' }
  end
  local release = RELEASES[reason] or `Capture released with the reason {reason}.`
  return { title = 'Capture ended', body = `{release} {RELEASED}`, level = 'warning' }
end

local function refused(
  event: lunette.InputCaptureChangedEvent,
  status: lunette.InputCaptureStatus
): notifications.Notification
  local reason = event.reason
  if reason == 'barrier' then
    return { title = 'Capture starts at the screen edge', body = BARRIER, level = 'info' }
  elseif reason == 'hidden' then
    return {
      title = 'Capture did not start',
      body = 'The headset runtime is not showing lunette.',
      level = 'warning',
    }
  elseif reason == 'unavailable' then
    local body = if presentation.opening(status) then OPENING else presentation.unavailable(status.unavailable)
    return { title = 'Capture is unavailable', body = body, level = 'warning' }
  end
  return {
    title = 'Capture did not start',
    body = `The start was refused with the reason {tostring(reason)}.`,
    level = 'warning',
  }
end

-- The notification for a start, an end, or a refusal. `toggle` names the capture toggle's input, when it has one.
function presentation.notice(
  event: lunette.InputCaptureChangedEvent,
  status: lunette.InputCaptureStatus,
  toggle: string?
): notifications.Notification?
  if event.change == 'started' then
    local release = if toggle then `{toggle}, or use the wrist menu, to end it.` else 'Use the wrist menu to end it.'
    return {
      title = 'Capture started',
      body = `The mouse and keyboard control lunette, and the host desktop receives none of their input. {release}`,
      level = 'info',
    }
  elseif event.change == 'ended' then
    return ended(event)
  elseif event.change == 'refused' then
    return refused(event, status)
  end
  return nil
end

-- The notification for a start that still waits for held keys and buttons.
presentation.PENDING = table.freeze {
  title = 'Capture is waiting',
  body = 'Capture starts once no key or button is held.',
  level = 'info',
} :: notifications.Notification

return presentation
