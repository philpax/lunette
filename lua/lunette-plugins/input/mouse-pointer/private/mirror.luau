-- Mirror passthrough: while it lasts, captured mouse motion goes to the host desktop as raw relative motion through the
-- mirror's host sink, and the buttons, the wheel, and every key go there too, so an application that locks the host
-- pointer works through the mirror. The plugin holds the mirror passthrough binding context for the mouse and
-- keyboard, which shadows every other mouse and keyboard binding, and its key handler runs before key routing and the
-- broker. Only captured input passes: the desktop window's input already reaches the host desktop, and injecting it
-- again would feed it back to the window. docs/development/ui/manipulation.md#mirror-passthrough records the design.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local frame = require '@lunette-contracts/frame'
local notifications = require '@lunette-contracts/notifications'
local vocabulary = require '@lunette-contracts/vocabulary'
local registrations = require '@lunette-plugins/input/binding-registrations'
local buttons = require './buttons'
local keys = require './passthrough'
local specs = require './specs'

local mirror = {}

export type Hooks = {
  -- Hides the cursor when mirror passthrough starts.
  read started: () -> (),
  -- Shows the cursor again where it was when mirror passthrough started.
  read ended: () -> (),
}

export type Mirror = {
  read active: (Mirror) -> boolean,
  -- Starts mirror passthrough over the surface under the cursor, or reports why it is unavailable. Does nothing over
  -- anything other than a monitor mirror.
  read start: (Mirror, vocabulary.Surface?) -> (),
  -- Takes a mouse event during mirror passthrough, or the release of a button that mirror passthrough pressed on the
  -- host. Answers whether the event belonged to mirror passthrough.
  read mouse: (Mirror, frame.HostMouseEvent) -> boolean,
}

-- Runs before key routing, which runs at -100 in the binding phase, as the key routing order requires.
local KEY_ORDER = -200

local TITLE = 'Mirror passthrough is unavailable'
local NEEDS_CAPTURE = 'Mirror passthrough sends captured input to the host desktop, so it needs host input capture.'
local LOCKED = "The monitor mirror's input is locked."
local NO_INPUT = 'The monitor mirror takes no input.'
local NOT_HOST = "The monitor mirror's input does not reach the host desktop."
local NO_RELATIVE = 'The host desktop takes no relative mouse motion from lunette.'

type Active = {
  read surface: vocabulary.Surface,
  read sink: lunette.Sink,
}

function mirror.new(
  context: plugin.Context,
  bound: registrations.Set,
  frameService: frame.Service,
  hooks: Hooks
): Mirror
  local active: Active? = nil
  local held = keys.new()
  -- The sink that the held keys were pressed on, which takes their releases.
  local keySink: lunette.Sink? = nil
  -- The buttons pressed on the host during mirror passthrough, each with the sink that takes its release.
  local pressed: { [lunette.PointerButton]: lunette.Sink } = {}
  local notifier: notifications.Service? = nil
  local owner: plugin.Context? = nil
  local toast: notifications.Handle? = nil

  local host: keys.Host = {
    key = function(code: number, down: boolean): boolean
      local sink = keySink
      return sink ~= nil and not sink.dead and sink:key(code, down)
    end,
    isDown = function(key: KeyCode): boolean
      return frameService:isKeyDown(key)
    end,
  }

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
    if not active then
      return
    end
    active = nil
    -- A modifier withheld for the ending chord is part of the passthrough that ended, so it never reaches the host once
    -- the user lets go of it.
    held.withheld = {}
    bound:hold('mirror-passthrough', {})
    hooks.ended()
  end

  local function chord(): keys.Chord
    local modifiers: { [lunette.ModifierName]: boolean } = { shift = true }
    modifiers[bound:modifier()] = true
    return { key = specs.PASSTHROUGH_KEY, modifiers = modifiers }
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

  frameService:onKey(context, {
    phase = 'binding',
    order = KEY_ORDER,
    run = function(event: frame.HostKeyEvent): boolean?
      if not active then
        keys.sync(held, host)
        return nil
      end
      if event.source ~= 'capture' then
        return true
      end
      if keys.press(held, event, chord(), host) and bound:applies('end-mirror-passthrough', 'keyboardMouse') then
        stop()
      end
      return true
    end,
  })
  frameService:onText(context, {
    phase = 'binding',
    order = KEY_ORDER,
    run = function(_event: frame.HostTextEvent): boolean?
      return if active then true else nil
    end,
  })
  frameService:onUpdate(context, {
    phase = 'input',
    run = function(_dt: number): ()
      keys.sync(held, host)
      -- A mirror that is locked or hidden takes no input, so passthrough over it ends.
      local current = active
      if current then
        local surface = current.surface
        if current.sink.dead or surface.dead or surface.locked or surface.hidden then
          stop()
        end
      end
    end,
  })

  -- Ending capture ends mirror passthrough, because the host desktop then receives the devices directly, and the
  -- native layer has released every key and button that host injection held.
  context:on {
    event = lunette.onInputCaptureChanged,
    run = function(event: lunette.InputCaptureChangedEvent): ()
      if event.change ~= 'ended' then
        return
      end
      keys.forget(held)
      table.clear(pressed)
      stop()
    end,
  }

  context:effect(function(): () -> ()
    return function(): ()
      keys.release(held, host)
      for button, sink in pressed do
        if not sink.dead then
          sink:button(button, false)
        end
      end
      table.clear(pressed)
    end
  end)

  return {
    active = function(_self: Mirror): boolean
      return active ~= nil
    end,
    start = function(_self: Mirror, surface: vocabulary.Surface?): ()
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
      active = { surface = surface, sink = sink }
      keySink = sink
      bound:hold('mirror-passthrough', { 'keyboardMouse' })
      hooks.started()
    end,
    mouse = function(_self: Mirror, event: frame.HostMouseEvent): boolean
      if event.kind == 'release' then
        local button = buttons.onHost(event.button)
        local sink = button and pressed[button]
        if button and sink then
          pressed[button] = nil
          if not sink.dead then
            sink:button(button, false)
          end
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
        local button = buttons.onHost(event.button)
        keys.flush(held, host)
        if button and not pressed[button] and sink:button(button, true) then
          pressed[button] = sink
        end
      elseif event.kind == 'wheel' then
        keys.flush(held, host)
        local units = lunette.scrollUnitsPerDetent()
        sink:scroll(event.dx * units, -event.dy * units)
      end
      return true
    end,
  }
end

return mirror
