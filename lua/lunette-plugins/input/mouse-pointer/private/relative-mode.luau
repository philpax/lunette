-- Relative mouse mode: while it lasts, captured mouse motion goes to the host desktop as raw relative motion through the
-- mirror's host sink, and the buttons and the wheel go there too, so an application that locks the host pointer works
-- through the mirror. Starting it gives the mirror keyboard focus, so every key follows the ordinary delivery to the
-- host. The leader ends it, because the leader is lunette's everywhere. Only captured input passes: the desktop window's
-- input already reaches the host desktop, and injecting it again would feed it back to the window.
-- docs/development/ui/manipulation.md#relative-mouse-mode records the design.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local focus = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'
local notifications = require '@lunette-contracts/notifications'
local buttons = require './buttons'

local relativeMode = {}

export type Hooks = {
  -- Hides the cursor when the mode starts.
  read started: () -> (),
  -- Shows the cursor again where it was when the mode started.
  read ended: () -> (),
}

export type RelativeMode = {
  read active: (RelativeMode) -> boolean,
  -- Starts the mode over the surface under the cursor for the pointer, or reports why it is unavailable. Does nothing
  -- over anything other than a monitor mirror.
  read start: (RelativeMode, interaction.Surface?, interaction.Pointer) -> (),
  read stop: (RelativeMode) -> (),
  -- Takes a mouse event while the mode lasts, or the release of a button that the mode pressed on the host. Answers
  -- whether the event belonged to it.
  read mouse: (RelativeMode, frame.HostMouseEvent) -> boolean,
}

local TITLE = 'Relative mouse mode is unavailable'
local NEEDS_CAPTURE = 'Relative mouse mode sends captured input to the host desktop, so it needs host input capture.'
local LOCKED = "The monitor mirror's input is locked."
local NO_INPUT = 'The monitor mirror takes no input.'
local NOT_HOST = "The monitor mirror's input does not reach the host desktop."
local NO_FOCUS = 'The monitor mirror did not take keyboard focus.'
local NO_RELATIVE = 'The host desktop takes no relative mouse motion from lunette.'

type Active = {
  read surface: interaction.Surface,
  read sink: lunette.Sink,
  -- Keeps a controller's ray over the mirror from pulling the host cursor back to where it points.
  read cursor: plugin.Effect,
}

function relativeMode.new(context: plugin.Context, hooks: Hooks): RelativeMode
  local frameService: frame.Service = context:require(frame.capability)
  local focusService: focus.Service = context:require(focus.capability)
  local interactionService: interaction.Service = context:require(interaction.capability)
  local active: Active? = nil
  -- The buttons pressed on the host during the mode, each with the sink that takes its release.
  local pressed: { [lunette.PointerButton]: lunette.Sink } = {}
  local notifier: notifications.Service? = nil
  local owner: plugin.Context? = nil
  local toast: notifications.Handle? = nil

  local function report(body: string): ()
    local service, poster = notifier, owner
    if not service or not poster or not poster:active() then
      return
    end
    if toast and not toast.dead then
      toast:dismiss()
    end
    toast = service:notify(poster, { title = TITLE, body = body, level = 'warning' })
  end

  local function stop(): ()
    local current = active
    if current then
      active = nil
      current.cursor:dispose()
      hooks.ended()
    end
  end

  context:child(plugin.consumer<<{}, {}>>({
    name = 'desktop/mouse-pointer/notifications',
    requires = { notifications.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local service: notifications.Service = child:require(notifications.capability)
      child:effect(function(): () -> ()
        notifier, owner = service, child
        return function(): ()
          notifier, owner, toast = nil, nil, nil
        end
      end)
    end,
  }).definition)

  frameService:onUpdate(context, {
    phase = 'input',
    run = function(_dt: number): ()
      -- A mirror that is locked or hidden takes no input, and one without keyboard focus no longer takes the keys.
      local current = active
      if current then
        local surface = current.surface
        if
          current.sink.dead
          or surface.dead
          or surface.locked
          or surface.hidden
          or focusService:focusedSink() ~= current.sink
        then
          stop()
        end
      end
    end,
  })

  -- Ending capture ends the mode, because the host desktop then receives the devices directly, and the native layer has
  -- released every button that host injection held.
  context:on {
    event = lunette.onInputCaptureChanged,
    run = function(event: lunette.InputCaptureChangedEvent): ()
      if event.change == 'ended' then
        table.clear(pressed)
        stop()
      end
    end,
  }

  context:effect(function(): () -> ()
    return function(): ()
      for button, sink in pressed do
        sink:button(button, false)
      end
      table.clear(pressed)
    end
  end)

  return {
    active = function(_self: RelativeMode): boolean
      return active ~= nil
    end,
    start = function(_self: RelativeMode, surface: interaction.Surface?, pointer: interaction.Pointer): ()
      if active or not surface or surface.kind ~= 'monitor' or surface.dead then
        return
      end
      if surface.locked then
        report(LOCKED)
        return
      end
      local sinkOf = surface.sink
      local sink = if sinkOf then sinkOf(surface) else nil
      if not sink or sink.dead then
        report(NO_INPUT)
        return
      elseif sink.domain ~= 'host' then
        report(NOT_HOST)
        return
      end
      if lunette.inputCapture().state ~= 'active' then
        report(NEEDS_CAPTURE)
        return
      end
      local support = lunette.relativeMotion()
      if not support.available then
        report(support.reason or NO_RELATIVE)
        return
      end
      pointer:focus(sink)
      if focusService:focusedSink() ~= sink then
        report(NO_FOCUS)
        return
      end
      active = { surface = surface, sink = sink, cursor = interactionService:holdHostCursor(context) }
      hooks.started()
    end,
    stop = function(_self: RelativeMode): ()
      stop()
    end,
    mouse = function(_self: RelativeMode, event: frame.HostMouseEvent): boolean
      if event.kind == 'release' then
        local button = buttons.fromNumber(event.button)
        local sink = button and pressed[button]
        if button and sink then
          -- The host's button outlives the monitor, so its sink still takes the release once the monitor has gone.
          pressed[button] = nil
          sink:button(button, false)
          return true
        end
      end
      local current = active
      if not current then
        return false
      end
      if event.source ~= 'capture' then
        return true
      end
      local sink = current.sink
      if event.kind == 'move' then
        if (event.dx ~= 0 or event.dy ~= 0) and not sink:moveRelative(event.dx, event.dy) then
          stop()
          report(lunette.relativeMotion().reason or NO_RELATIVE)
        end
      elseif event.kind == 'press' then
        local button = buttons.fromNumber(event.button)
        if button and not pressed[button] then
          focusService:leadModifiers(sink)
          if sink:button(button, true) then
            pressed[button] = sink
          end
        end
      elseif event.kind == 'wheel' then
        focusService:leadModifiers(sink)
        local units = lunette.scrollUnitsPerDetent()
        sink:scroll(event.dx * units, -event.dy * units)
      end
      return true
    end,
  }
end

return relativeMode
